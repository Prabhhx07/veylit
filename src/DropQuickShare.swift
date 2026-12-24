// Veylit Drop — talking to Android's built-in Quick Share.
//
//   discovery   Bonjour. A phone publishes its service while its Quick Share
//               screen is open, or after scanning a QR code Veylit shows.
//               (Phones also wake up for a Bluetooth beacon, but macOS doesn't
//               let apps send that kind. The QR code is the way around it.)
//   connection  TCP, straight to the phone over the shared network
//   session     UKEY2 key exchange → every message encrypted and signed
//   transfer    Android asks the person to accept, then the Mac *pushes* the
//               files in chunks, read from disk as the network takes them, so
//               nothing is ever loaded whole into memory.

import Foundation
import Network
import UniformTypeIdentifiers

// MARK: - Discovery

/// Watches the network for devices offering Quick Share.
final class QuickShareDiscovery: @unchecked Sendable {
    struct Found: Equatable {
        /// Four characters the device picks anew each time it shows itself.
        let id: String
        let advert: QuickShareAdvert
        let endpoint: NWEndpoint
    }

    private let q = DispatchQueue(label: "app.veylit.drop.quickshare.discovery")
    private var browser: NWBrowser?
    /// Tests publish their phone on this same Mac; normally those are skipped
    /// (another Quick Share app running here, say).
    private let includeThisMac: Bool
    /// Everything in sight, each time that changes.
    var onChange: (([Found]) -> Void)?
    /// macOS is keeping Veylit off the local network.
    var onBlocked: ((Bool) -> Void)?

    init(includeThisMac: Bool = false) { self.includeThisMac = includeThisMac }

    func start() {
        q.async { [self] in
            guard browser == nil else { return }
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: QuickShareAdvert.serviceType, domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self, self.browser === b else { return }
                self.onChange?(self.read(results))
            }
            b.stateUpdateHandler = { [weak self] state in
                guard let self, self.browser === b else { return }
                switch state {
                case .ready: self.onBlocked?(false)
                case .waiting(.dns(let code)) where code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied): self.onBlocked?(true)
                case .failed: // Bonjour restarted, or the network changed under it.
                    self.browser = nil
                    self.q.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.wanted == true { self?.start() } }
                default: break
                }
            }
            wanted = true
            browser = b
            b.start(queue: q)
        }
    }
    private var wanted = false

    func stop() {
        q.async { [self] in
            wanted = false
            browser?.cancel(); browser = nil
            onChange?([])
        }
    }

    private func read(_ results: Set<NWBrowser.Result>) -> [Found] {
        var seen: [String: Found] = [:]
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint, let id = QuickShareAdvert.endpointID(serviceName: name),
                  includeThisMac || !r.interfaces.contains(where: { $0.type == .loopback }),
                  case .bonjour(let txt) = r.metadata, let n = txt["n"], let info = Data(base64URL: n),
                  let advert = QuickShareAdvert(Array(info)) else { continue }
            seen[id] = Found(id: id, advert: advert, endpoint: r.endpoint)
        }
        return seen.values.sorted { $0.id < $1.id }
    }
}

/// Phones that were listed but didn't answer. One that leaves without a goodbye
/// (switched off, out of range) can stay listed on the network for over an
/// hour, so it's left out until its announcement goes away or it scans a code.
struct SilentPhones {
    private var ids: Set<String> = []

    mutating func add(_ id: String) { ids.insert(id) }

    mutating func filter(_ found: [QuickShareDiscovery.Found], scanned: (QuickShareAdvert) -> Bool) -> [QuickShareDiscovery.Found] {
        ids.formIntersection(found.filter { !scanned($0.advert) }.map(\.id))
        return found.filter { !ids.contains($0.id) }
    }
}

// MARK: - Sender

/// Sends files to one device through Quick Share. Everything runs on a private
/// serial queue; `run` returns once the phone has everything.
final class QuickShareSender: @unchecked Sendable {
    enum Event { case connecting, pin(String), waitingForAcceptance, accepted, progress(UInt64), finished }

    /// Seconds between pings, and how long a silent phone is waited for.
    static let keepAlive = 5, silence = 30
    static let chunk = 512 << 10
    private static let window = 4
    private static let maxMessage = 1 << 20

    private enum Stage { case greeting, confirming, secure, offered, sending, delivered }
    private struct Item { let file: DropSendFile, id: Int64 }

    private let q = DispatchQueue(label: "app.veylit.drop.quickshare", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let link: DropLink
    private let items: [Item]
    private let name: String
    private let invite: QuickShareInvite?
    private let onEvent: (Event) -> Void
    private let hello = Ukey2Client()
    private var framer = LengthFramer()
    private var cipher: QuickShareCipher?
    private var auth: [UInt8] = []
    private var stage = Stage.greeting
    private var incoming: [Int64: [UInt8]] = [:]
    private var introduced = false
    private var over = false
    private var finish: CheckedContinuation<Void, Error>?
    private var pulse: DispatchSourceTimer?
    private var heard = DispatchTime.now()
    private var pings: UInt64 = 0

    /// How long to wait for each answer, in seconds.
    struct Patience { var reply = 15.0, accept = 60.0, goodbye = 60.0 }
    var patience = Patience()

    private var index = 0
    private var offset: UInt64 = 0
    private var inFlight = 0
    private var sent: UInt64 = 0

    /// `invite` is the QR code this phone scanned, if it scanned one.
    init(link: DropLink, name: String, files: [DropSendFile], invite: QuickShareInvite? = nil, onEvent: @escaping (Event) -> Void) {
        self.link = link
        self.name = name
        self.invite = invite
        self.onEvent = onEvent
        items = files.map { Item(file: $0, id: .random(in: 1 ... .max)) }
    }

    func run() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                q.async {
                    guard !self.over else { c.resume(throwing: DropError.cancelled); return }
                    self.finish = c
                    self.begin()
                }
            }
        } onCancel: { self.cancel() }
    }

    /// Stops the transfer and tells the phone.
    func cancel() {
        q.async {
            guard !self.over else { return }
            if self.cipher != nil, self.stage != .confirming {
                if self.stage == .sending, self.items.indices.contains(self.index) {
                    let item = self.items[self.index]
                    self.post(OfflineFrame.payloadCancelled(id: item.id, kind: OfflineFrame.PayloadKind.file, total: item.file.size, offset: self.offset))
                }
                self.share(SharingFrame.cancel())
                self.post(OfflineFrame.disconnection())
            }
            self.end(DropError.cancelled)
        }
    }

    private func end(_ error: Error?) {
        guard !over else { return }
        over = true
        pulse?.cancel(); pulse = nil
        if error == nil { onEvent(.finished) }
        if let error { finish?.resume(throwing: error) } else { finish?.resume() }
        finish = nil
        link.close() // Sends what's still queued first, so the phone hears why.
    }

    // MARK: Session

    private func begin() {
        onEvent(.connecting)
        link.start(queue: q, onData: { [weak self] bytes in self?.q.async { self?.receive(bytes) } },
                   onClose: { [weak self] error in self?.q.async { self?.closed(error) } })
        let info = QuickShareAdvert(name: name, kind: .laptop).bytes
        plain(OfflineFrame.connectionRequest(endpointID: QuickShareAdvert.newEndpointID(), name: name, info: info))
        plain(hello.clientInit)
        q.asyncAfter(deadline: .now() + patience.reply) { [weak self] in
            guard let self, self.stage != .offered, self.stage != .sending, self.stage != .delivered else { return }
            self.end(DropError.timedOut("The phone didn't answer in time."))
        }
    }

    private func receive(_ bytes: [UInt8]) {
        guard !over else { return }
        heard = .now()
        do { for message in try framer.push(bytes) where !over { try handle(message) } } catch { end(error) }
    }

    private func handle(_ message: [UInt8]) throws {
        switch stage {
        case .greeting:
            let secrets = try hello.secrets(serverInit: message)
            auth = secrets.auth
            plain(hello.clientFinish)
            plain(OfflineFrame.connectionAccepted())
            cipher = QuickShareCipher(next: secrets.next)
            stage = .confirming
        case .confirming:
            // The phone's last message in the clear: it's in, too.
            let frame = try ProtoMessage(message)
            guard let v1 = try frame.message(2) else { throw DropError.malformed("connection reply") }
            guard v1.uint(1) == OfflineFrame.Kind.connectionResponse else { return }
            guard try v1.message(3)?.uint(3) ?? 1 == 1 else { throw DropError.declined }
            stage = .secure
            onEvent(.pin(QuickShareKeys.pin(auth)))
            startPulse()
            // Android throws away whatever arrives before it has finished setting
            // the connection up, and then waits forever. Its own first message
            // means it's ready, so the Mac lets the phone speak first.
            q.asyncAfter(deadline: .now() + 2) { [weak self] in self?.introduceMac() }
        default:
            guard let cipher, let v1 = try ProtoMessage(cipher.open(message)).message(2) else { throw DropError.malformed("message") }
            try handleOffline(v1)
        }
    }

    private func introduceMac() {
        guard !introduced, !over else { return }
        introduced = true
        share(SharingFrame.pairedKey(signature: invite?.signature(auth: auth)))
    }

    private func handleOffline(_ v1: ProtoMessage) throws {
        switch v1.uint(1) {
        case OfflineFrame.Kind.payload: if let p = try v1.message(4) { try handlePayload(p) }
        case OfflineFrame.Kind.keepAlive:
            let ping = try v1.message(6)
            if ping?.bool(1) != true { post(OfflineFrame.keepAlive(ack: true, sequence: ping?.uint(2) ?? 0)) }
        case OfflineFrame.Kind.upgrade:
            // The phone would like another radio (Wi-Fi Direct, usually). A Mac has none of them.
            if let u = try v1.message(5), u.uint(1) == 1 { post(OfflineFrame.upgradeFailed(medium: try u.message(2)?.uint(1) ?? 0)) }
        case OfflineFrame.Kind.disconnection:
            if try v1.message(7)?.bool(1) == true, try v1.message(7)?.bool(2) != true { post(OfflineFrame.disconnection(ack: true)) }
            // It says goodbye once it has everything. That, and nothing less,
            // is what makes a send count as done.
            if stage == .delivered { end(nil) } else { closed(nil) }
        default: break // Newer phones may send more; none of it is needed.
        }
    }

    private func handlePayload(_ p: ProtoMessage) throws {
        guard let head = try p.message(2), let id = head.int(1) else { throw DropError.malformed("payload") }
        if p.uint(1) == 2 { // CONTROL
            if items.contains(where: { $0.id == id }), let event = try p.message(4)?.uint(1), event == 1 || event == 2 {
                throw DropError.refused(event == 1 ? "The phone couldn't save the file." : "Stopped on the phone.")
            }
            return
        }
        guard p.uint(1) == 1, head.uint(2) == OfflineFrame.PayloadKind.bytes, let chunk = try p.message(3) else { return }
        var buffer = incoming[id] ?? []
        guard chunk.uint(2) ?? 0 == UInt64(buffer.count) else { throw DropError.malformed("payload order") }
        if let body = chunk.slice(3) { buffer += body }
        guard buffer.count <= Self.maxMessage, incoming.count < 16 else { throw DropError.malformed("payload size") }
        guard (chunk.uint(1) ?? 0) & 1 == 1 else { incoming[id] = buffer; return }
        incoming[id] = nil
        if let v1 = try ProtoMessage(buffer).message(2) { try handleSharing(v1) }
    }

    private func handleSharing(_ v1: ProtoMessage) throws {
        switch v1.uint(1) {
        case SharingFrame.Kind.pairedKey:
            introduceMac()
            share(SharingFrame.pairedResult())
        case SharingFrame.Kind.pairedResult where stage == .secure:
            stage = .offered
            share(SharingFrame.introduction(items.map { .init(id: $0.id, name: $0.file.name, size: $0.file.size, mime: Self.mime($0.file.name), folder: $0.file.folder) }))
            onEvent(.waitingForAcceptance)
            q.asyncAfter(deadline: .now() + patience.accept) { [weak self] in
                guard let self, self.stage == .offered else { return }
                self.share(SharingFrame.cancel())
                self.end(DropError.timedOut("Nobody accepted on the phone."))
            }
        case SharingFrame.Kind.response where stage == .offered:
            switch try v1.message(3)?.uint(1) {
            case SharingFrame.Answer.accept:
                stage = .sending
                onEvent(.accepted)
                pump()
            case SharingFrame.Answer.noSpace: throw DropError.refused("There isn't enough space on the phone.")
            case SharingFrame.Answer.unsupported: throw DropError.refused("The phone can't take this kind of file.")
            case SharingFrame.Answer.timedOut: throw DropError.timedOut("Nobody accepted on the phone.")
            default: throw DropError.declined
            }
        case SharingFrame.Kind.cancel: throw stage == .sending || stage == .delivered ? DropError.refused("Stopped on the phone.") : DropError.declined
        default: break
        }
    }

    /// The connection ended without the goodbye that means success.
    private func closed(_ error: Error?) {
        guard !over else { return }
        switch stage {
        case .offered: end(DropError.refused("The phone closed the connection."))
        case .sending: end(DropError.io("The connection to the phone dropped."))
        case .delivered: end(DropError.io("The phone left before confirming. Check whether the files arrived."))
        default: end(DropError.unreachable("The phone closed the connection."))
        }
    }

    // MARK: Files

    /// Keeps a few chunks on their way: enough to fill the network, few enough
    /// that Cancel is quick and memory stays flat.
    private func pump() {
        while !over, stage == .sending, inFlight < Self.window {
            guard index < items.count else {
                if inFlight == 0 { stage = .delivered; awaitGoodbye() }
                return
            }
            let item = items[index], size = item.file.size
            let count = Int(min(UInt64(Self.chunk), size - offset)), last = offset + UInt64(count) == size
            do {
                // Like Android, the data goes first and an empty chunk closes the file.
                if count > 0 { try push(item, count: count, last: false) }
                if last { try push(item, count: 0, last: true); index += 1; offset = 0 }
            } catch { end(error) }
        }
    }

    private func push(_ item: Item, count: Int, last: Bool) throws {
        guard let cipher else { return }
        let at = offset
        let prefix = OfflineFrame.chunkPrefix(id: item.id, kind: OfflineFrame.PayloadKind.file, total: item.file.size, offset: at, last: last, count: count)
        let frame = try cipher.seal(prefix: prefix, bodyCount: count) { try item.file.read(at: at, count: count, into: $0) }
        offset += UInt64(count)
        inFlight += 1
        link.send(frame) { [weak self] error in
            self?.q.async {
                guard let self, !self.over else { return }
                if error != nil { self.closed(error); return }
                self.inFlight -= 1
                self.sent += UInt64(count)
                if count > 0 { self.onEvent(.progress(self.sent)) }
                self.pump()
            }
        }
    }

    private func awaitGoodbye() {
        q.asyncAfter(deadline: .now() + patience.goodbye) { [weak self] in
            self?.end(DropError.timedOut("The phone didn't confirm it got everything."))
        }
    }

    static func mime(_ name: String) -> String {
        UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }

    // MARK: Sending messages

    private func plain(_ message: [UInt8]) { write(LengthFramer.prefix(message.count) + message) }

    /// An encrypted connection-layer message.
    private func post(_ frame: [UInt8]) {
        guard let cipher else { return }
        do { write(try cipher.seal(frame)) } catch { end(error) }
    }

    /// An encrypted sharing-layer message: a payload of its own, then its closing chunk.
    private func share(_ message: [UInt8]) {
        let id = Int64.random(in: 1 ... .max), kind = OfflineFrame.PayloadKind.bytes, total = UInt64(message.count)
        post(OfflineFrame.chunkPrefix(id: id, kind: kind, total: total, offset: 0, last: false, count: message.count) + message)
        post(OfflineFrame.chunkPrefix(id: id, kind: kind, total: total, offset: total, last: true, count: 0))
    }

    private func write(_ bytes: [UInt8]) {
        link.send(bytes) { [weak self] error in if error != nil { self?.q.async { self?.closed(error) } } }
    }

    /// Android hangs up on a peer that goes quiet, however busy the transfer.
    private func startPulse() {
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + .seconds(Self.keepAlive), repeating: .seconds(Self.keepAlive))
        t.setEventHandler { [weak self] in
            guard let self, !self.over else { return }
            if DispatchTime.now().uptimeNanoseconds - self.heard.uptimeNanoseconds > UInt64(Self.silence) * 1_000_000_000 {
                self.end(DropError.timedOut("The phone stopped answering.")); return
            }
            self.pings += 1
            self.post(OfflineFrame.keepAlive(ack: false, sequence: self.pings))
        }
        t.resume()
        pulse = t
    }
}
