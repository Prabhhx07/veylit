// Quick Share tests. Run with scripts/test.sh.
//
// Three layers, each checked against something Veylit didn't write:
//   bytes     every message against Google's own .proto files and protobuf
//             runtime, the key exchange and encryption against vectors worked
//             out separately (P-256 and HKDF from their definitions, AES from
//             OpenSSL), and an advert recorded from a real Android 17 phone image
//   sessions  whole transfers to a simulated phone over real TCP. It behaves
//             the way Google's receiver was seen to: it throws away messages
//             that come too early, refuses empty files, hangs up when done
//   model     folders, help, and data saved by older versions
//
//   --only bytes|sessions|big|model   runs one part
//   --receive <folder> <port>         stays up as a phone for the app to send to

import Foundation
import Network
import CryptoKit

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ ok: Bool, _ what: String) {
    if ok { print("  ok  \(what)") } else { failures += 1; print("FAIL  \(what)") }
}
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
func unhex(_ s: String) -> [UInt8] {
    let d = Array(s.utf8).map { $0 > 57 ? $0 - 87 : $0 - 48 }
    return stride(from: 0, to: d.count, by: 2).map { d[$0] << 4 | d[$0 + 1] }
}
func throwsError(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }
func footprintMB() -> Double {
    var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1_048_576
}
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("veylit-quickshare-tests-\(getpid())")
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func makeFile(_ name: String, size: Int, in dir: URL = tmp) -> URL {
    let u = dir.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: u.path, contents: nil)
    let h = try! FileHandle(forWritingTo: u)
    var left = size
    while left > 0 { let n = min(left, 8 << 20); h.write(Data(QuickShareKeys.random(min(n, 65536))) + Data(count: max(0, n - 65536))); left -= n }
    try? h.close()
    return u
}
func sha(_ u: URL) -> String {
    guard let h = try? FileHandle(forReadingFrom: u) else { return "missing" }
    var s = SHA256()
    while autoreleasepool(invoking: { () -> Bool in
        guard let d = try? h.read(upToCount: 4 << 20), !d.isEmpty else { return false }
        s.update(data: d); return true
    }) {}
    return hex(Array(s.finalize()))
}

// MARK: - Bytes

func testBytes() throws {
    print("Messages, against Google's protobuf definitions")
    let id: Int64 = -9212222039313124694, big: UInt64 = 5_000_000_000
    let files: [SharingFrame.File] = [.init(id: 42, name: "Résumé.pdf", size: big, mime: "application/pdf", folder: nil),
                                      .init(id: -5, name: "p.jpg", size: 9, mime: "image/jpeg", folder: "Trip/Day 1")]
    for (what, mine, theirs) in [
        ("keep-alive", OfflineFrame.keepAlive(ack: true, sequence: 7), "080112080805320408011007"),
        ("goodbye", OfflineFrame.disconnection(ack: true), "0801120808063a0408011001"),
        ("bandwidth upgrade refusal", OfflineFrame.upgradeFailed(medium: 8), "0801120a08042a06080512020808"),
        ("cancelled file", OfflineFrame.payloadCancelled(id: id, kind: 2, total: big, offset: 524_288), "080112230803221f0802121308aae5ddd5d19be793800110021880e497d0122206080210808020"),
        ("file chunk past 4 GB", OfflineFrame.chunkPrefix(id: id, kind: 2, total: big, offset: 4_294_967_296, last: false, count: 300) + [UInt8](repeating: 0xab, count: 300), "080112d802080322d3020801121508aae5ddd5d19be793800110021880e497d01220001ab70208001080808080101aac02abababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababababab"),
        ("closing chunk", OfflineFrame.chunkPrefix(id: id, kind: 2, total: big, offset: 4_294_967_296, last: true, count: 0), "08011227080322230801121508aae5ddd5d19be793800110021880e497d01220001a080801108080808010"),
        ("introduction, with a folder", SharingFrame.introduction(files), "080112700801126c0a2b0a0c52c3a973756dc3a92e7064661005182a2080e497d0122a0f6170706c69636174696f6e2f706466302a0a390a05702e6a7067100118fbffffffffffffffff0120092a0a696d6167652f6a70656730fbffffffffffffffff013a0a547269702f446179203130014001"),
        ("paired key result", SharingFrame.pairedResult(), "0801120608042a020803"),
        ("cancel", SharingFrame.cancel(), "080112020806"),
    ] { check(hex(mine) == theirs, what) }
    let request = try ProtoMessage(OfflineFrame.connectionRequest(endpointID: "aB3x", name: "Mac", info: [1, 2])).message(2)?.message(2)
    check(request?.string(1) == "aB3x" && request?.string(2) == "Mac" && request?.data(6) == [1, 2] && request?.uint(5) == 5, "connection request")

    print("Key exchange and encryption, against separate vectors")
    let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(SHA256.hash(data: Data("client".utf8))))
    let hello = Ukey2Client(key: key, random: Array(0..<32))
    check(hex(hello.clientInit) == "080212830108011220000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f1a440864124061d328104b41632ce8ce3512afec6e337a454e89418de5bcb6d74bf7953444caa0032cf5a7de23e8b27a1894df50230858906e18a62c726932f38a73ea1ee81022174145535f3235365f4342432d484d41435f534841323536", "client init, with its commitment")
    check(hex(hello.clientFinish) == "0804124c0a4a080112460a21009ab6ac78e58ffb25f770c0de03372b995eb9f721a1c0124abedd5ef026154f0d122100f2c71661a72601a6e887075bb9062cb2c2a6bd492b4e4e96ba58064fe7cda64e", "client finish, key with its top bit set")
    let secrets = try hello.secrets(serverInit: unhex("0803127108011220000000000000000000000000000000000000000000000000000000000000000018642249080112450a21009030f3fc186fb5cc968e9ca241e9b47f92b0e9f29f03303b8c4eb5c0c28537de12204ca3392cb6e21a3acb52de5c77f90b316decaf79c8f96a444a8bfbb923eb4c23"))
    check(hex(secrets.auth) == "fa08e8cd9c807a992a83324a355ac045f908b6cdb983cc792f2a45978bed73d1", "authentication secret")
    check(hex(secrets.next) == "3199bfd247959bc8fb3aea0ccaf5c741f4513b2bf58cc5c383f1caad558aef3f", "session secret")
    check(QuickShareKeys.pin(secrets.auth) == "3179", "PIN")
    let first = unhex("0a400a1c080110022a10000102030405060708090a0b0c0d0e0f3204080d100112200005d7fc153f4845a5da7fb99aab49eb1cd701b24e8ab54de4de126ace2618b71220025cc32c1dd0fc6cf75361aa9ae6842990501b6f968a570ac1c09a89e711e4f4"), second = unhex("0a300a1c080110022a10000102030405060708090a0b0c0d0e0f3204080d10011210f4ef67b11b18576c44890b0ffc00fb861220f55360fad99f2981a1d68ecd288e7e9a03a6714c7a10a568aeeefd9ce8afe6c1")
    let mac = QuickShareCipher(next: secrets.next)
    check(try mac.open(first) == Array("hello from the phone".utf8) && mac.open(second) == Array("again".utf8), "opens messages sealed with OpenSSL")
    check(throwsError { _ = try QuickShareCipher(next: secrets.next).open(second) }, "refuses a message that skips ahead")
    check(throwsError { let c = QuickShareCipher(next: secrets.next); _ = try c.open(first); _ = try c.open(first) }, "refuses a repeated message")
    check(throwsError { _ = try QuickShareCipher(next: secrets.next, isClient: false).open(first) }, "refuses its own messages sent back")
    var altered = 0
    for i in first.indices { var b = first; b[i] ^= 1; if throwsError({ _ = try QuickShareCipher(next: secrets.next).open(b) }) { altered += 1 } }
    check(altered == first.count, "refuses every one of \(first.count) altered copies")
    let sealed = try QuickShareCipher(next: secrets.next).seal(prefix: Array("abc".utf8), bodyCount: 1000, iv: Array(0..<16)) { $0.initializeMemory(as: UInt8.self, repeating: 7) }
    let signed = try ProtoMessage(Array(sealed[4...]))
    check(Array(sealed[..<4]) == LengthFramer.prefix(sealed.count - 4), "sealed frame carries its length")
    let mine = Array(HMAC<SHA256>.authenticationCode(for: signed.data(1)!, using: SymmetricKey(data: unhex("dbc62fa94dfb00d9139fe75edc01e1e46f89759fe738c1d4848861534769831d"))))
    check(signed.data(2) == mine, "signature, with the client's own key")
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
    p.arguments = ["enc", "-d", "-aes-256-cbc", "-K", "0859aebc318d7c5462698c372e7fbc73e07dba350fde721b95cda98ad2813705", "-iv", hex(Array(0..<16))]
    p.standardInput = i; p.standardOutput = o
    try p.run(); i.fileHandleForWriting.write(Data(try ProtoMessage(signed.data(1)!).data(2)!)); try i.fileHandleForWriting.close()
    let opened = try ProtoMessage(Array(o.fileHandleForReading.readDataToEndOfFile()))
    check(opened.data(1) == Array("abc".utf8) + [UInt8](repeating: 7, count: 1000) && opened.uint(2) == 1, "OpenSSL opens what Veylit sealed")

    print("Phones and codes")
    let invite = QuickShareInvite(key: try .init(rawRepresentation: Data(unhex("a7007520c309be5add968410960bb514a60041298275e29a1addb7c2a46fd98f"))))
    let real = QuickShareAdvert(Array(Data(base64URL: "MmackRwBTB2ev_YqTWRkK8IBLhhg7peGJU_3br99dyzSJjo1OzMw9oub0EnDmSgq2TZR4sCcZG9DXaOf3fK0nac")!))!
    check(real.name == nil && real.kind == .phone, "reads a real phone's advert, hidden")
    check(invite.match(real) == .hidden(name: "sdk_gphone64_arm64"), "the code's owner can read its name")
    check(QuickShareInvite().match(real) == nil, "nobody else can")
    check(invite.match(QuickShareAdvert(name: "Pixel", kind: .phone, qrData: invite.token)) == .visible, "matches a visible phone that scanned the code")
    check(invite.match(QuickShareAdvert(name: "Pixel", kind: .phone)) == nil, "ignores a phone that didn't")
    var parities = Set<UInt8>(), verified = 0
    for _ in 0..<40 {
        let one = QuickShareInvite()
        let payload = Array(Data(base64URL: one.url.absoluteString.components(separatedBy: "#key=")[1])!)
        parities.insert(payload[2])
        // The phone rebuilds the key from the code alone.
        let k = try P256.Signing.PublicKey(compressedRepresentation: Data(payload[2...]))
        if let s = one.signature(auth: [1, 2, 3]), k.isValidSignature(try .init(rawRepresentation: Data(s)), for: Data([1, 2, 3])) { verified += 1 }
    }
    check(parities == [2, 3] && verified == 40, "signatures hold for both kinds of key")
    let ad = QuickShareAdvert(QuickShareAdvert(name: "Ana’s 📱", kind: .tablet, qrData: [9, 9]).bytes)
    check(ad?.name == "Ana’s 📱" && ad?.kind == .tablet && ad?.qrData == [9, 9], "advert round trip")
    check(QuickShareAdvert.clean("Pixel\n\u{202E}gpj.exe\u{0007}") == "Pixelgpj.exe" && QuickShareAdvert.clean(" \n ") == nil, "strangers' names lose control and direction characters")
    check(QuickShareAdvert.endpointID(serviceName: "IzNRRVD8n14AAA") == "3QEP" && QuickShareAdvert.endpointID(serviceName: "nonsense") == nil, "service names")

    print("Broken input")
    var framer = LengthFramer(), got: [[UInt8]] = []
    let stream = LengthFramer.prefix(3) + [1, 2, 3] + LengthFramer.prefix(1) + [4]
    for b in stream { got += try framer.push([b]) }
    check(got == [[1, 2, 3], [4]], "messages split one byte at a time")
    check(throwsError { var f = LengthFramer(); _ = try f.push([0x7f, 0xff, 0xff, 0xff]) }, "a 2 GB message is refused before it's read")
    var rng = SystemRandomNumberGenerator(), survived = 0
    for _ in 0..<20_000 {
        let junk = (0..<Int.random(in: 0...80)).map { _ in UInt8.random(in: 0...255, using: &rng) }
        if let m = try? ProtoMessage(junk) { _ = try? m.message(2)?.messages(1) }
        _ = QuickShareAdvert(junk); _ = try? hello.secrets(serverInit: junk)
        survived += 1
    }
    check(survived == 20_000, "20,000 random messages, no crash")
}

// MARK: - A simulated phone

final class SimulatedPhone: @unchecked Sendable {
    enum Mood: Equatable {
        case accept, decline, full, silent, mute, cancels(after: UInt64), drops(after: UInt64), vanishes, tampers
        case badKey
    }
    let q = DispatchQueue(label: "phone", autoreleaseFrequency: .workItem)
    let folder: URL
    var mood = Mood.accept
    /// Knows the code it scanned, as a real one does.
    var scanned: URL?
    var prompted = false, sawCancel = false, pin = "", macName = "", received: [(path: String, sha: String)] = [], earlyMessages = 0, pings = 0
    private var listener: NWListener!
    private var session: Session?
    private(set) var port: UInt16 = 0

    init(folder: URL, port: UInt16 = 0, advert: (id: String, info: [UInt8])? = nil) {
        self.folder = folder
        listener = try! NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port) ?? .any)
        if let advert {
            listener.service = .init(name: QuickShareAdvert.serviceName(endpointID: advert.id), type: QuickShareAdvert.serviceType, txtRecord: NWTXTRecord(["n": Data(advert.info).base64URL]))
        }
        listener.newConnectionHandler = { [weak self] c in guard let self else { return }; self.session = Session(self, c) }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: q)
        ready.wait()
        self.port = listener.port!.rawValue
    }
    func stop() { listener.cancel(); q.sync { session?.close(); session = nil } }

    /// One connection. Written from the receiver's side of Google's sources.
    final class Session {
        unowned let phone: SimulatedPhone
        let c: NWConnection
        var framer = LengthFramer(), cipher: QuickShareCipher!, step = 0, ready = false
        var clientInit: [UInt8] = [], serverInit: [UInt8] = [], auth: [UInt8] = []
        let key = P256.KeyAgreement.PrivateKey()
        var buffers: [Int64: [UInt8]] = [:]
        struct Incoming { let path: String, size: UInt64, handle: FileHandle, url: URL; var at: UInt64 = 0 }
        var files: [Int64: Incoming] = [:], left = 0, total: UInt64 = 0

        init(_ p: SimulatedPhone, _ c: NWConnection) { phone = p; self.c = c; c.start(queue: p.q); read() }
        func close() { c.cancel() }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] d, _, done, e in
                guard let self else { return }
                if let d { do { for m in try self.framer.push(Array(d)) { try self.handle(m) } } catch { print("      phone: \(error)"); self.close(); return } }
                if !done && e == nil { self.read() }
            }
        }
        func raw(_ b: [UInt8]) { c.send(content: LengthFramer.prefix(b.count) + b, completion: .idempotent) }
        func post(_ f: [UInt8]) { var s = try! cipher.seal(f); if phone.mood == .tampers, phone.prompted { s[s.count - 1] ^= 1 }; c.send(content: s, completion: .idempotent) }
        func share(_ m: [UInt8]) {
            let id = Int64.random(in: .min ... .max)
            post(OfflineFrame.chunkPrefix(id: id, kind: 1, total: UInt64(m.count), offset: 0, last: false, count: m.count) + m)
            post(OfflineFrame.chunkPrefix(id: id, kind: 1, total: UInt64(m.count), offset: UInt64(m.count), last: true, count: 0))
        }
        func answer(_ status: UInt64) { var w = ProtoWriter(); w.uint(1, 1); w.message(2) { $0.uint(1, 2); $0.message(3) { $0.uint(1, status) } }; share(w.bytes) }
        func goodbye() { post(OfflineFrame.disconnection()); phone.q.asyncAfter(deadline: .now() + 0.05) { self.close() } }

        func handle(_ m: [UInt8]) throws {
            step += 1
            switch step {
            case 1:
                let r = try ProtoMessage(m).message(2)!.message(2)!
                phone.macName = r.string(2) ?? ""
                precondition(QuickShareAdvert(r.data(6)!)?.name == phone.macName)
            case 2:
                clientInit = m
                serverInit = Ukey2Client.wrap(3) { w in
                    w.uint(1, 1); w.data(2, QuickShareKeys.random(32)); w.uint(3, 100)
                    w.data(4, self.phone.mood == .badKey ? { var k = QuickShareKeys.encode(self.key.publicKey); k[k.count - 1] ^= 1; return k }() : QuickShareKeys.encode(self.key.publicKey))
                }
                raw(serverInit)
            case 3:
                let commitment = try ProtoMessage(clientInit).message(2)!.message(3)!.data(2)!
                precondition(commitment == Array(SHA512.hash(data: m)), "commitment")
                let mac = try QuickShareKeys.decode(ProtoMessage(m).message(2)!.data(1)!)
                let secret = try key.sharedSecretFromKeyAgreement(with: mac).withUnsafeBytes { Array(SHA256.hash(data: Data($0))) }
                let s = Ukey2Client.derive(secret, transcript: clientInit + serverInit)
                auth = s.auth; phone.pin = QuickShareKeys.pin(auth)
                cipher = QuickShareCipher(next: s.next, isClient: false)
                raw(OfflineFrame.connectionAccepted())
                // Real phones need a moment here, and lose whatever arrives meanwhile.
                phone.q.asyncAfter(deadline: .now() + 0.15) { self.ready = true; if self.phone.mood != .mute { self.share(SharingFrame.pairedKey(signature: nil)); self.post(OfflineFrame.keepAlive(ack: false, sequence: 0)) } }
            case 4: break // the Mac's own accept, still in the clear
            default: try secure(ProtoMessage(cipher.open(m)).message(2)!)
            }
        }
        func secure(_ v: ProtoMessage) throws {
            if v.uint(1) == 5 { phone.pings += 1; if try v.message(6)?.bool(1) != true { post(OfflineFrame.keepAlive(ack: true, sequence: try v.message(6)?.uint(2) ?? 0)) }; return }
            guard v.uint(1) == 3, let p = try v.message(4), let head = try p.message(2), let id = head.int(1) else { return }
            guard ready else { phone.earlyMessages += 1; return }
            guard p.uint(1) == 1, let chunk = try p.message(3) else { return }
            let last = (chunk.uint(1) ?? 0) & 1 == 1, body = chunk.data(3) ?? []
            if head.uint(2) == 1 {
                buffers[id, default: []] += body
                if last { try sharing(ProtoMessage(buffers.removeValue(forKey: id)!).message(2)!) }
                return
            }
            guard var f = files[id] else { throw DropError.malformed("unannounced file") }
            guard chunk.uint(2) == f.at else { throw DropError.malformed("chunk order") }
            f.handle.write(Data(body)); f.at += UInt64(body.count); total += UInt64(body.count)
            files[id] = f
            if case .cancels(let n) = phone.mood, total >= n { phone.mood = .accept; share(SharingFrame.cancel()); return }
            if case .drops(let n) = phone.mood, total >= n { close(); return }
            guard last else { return }
            guard f.at == f.size else { throw DropError.malformed("size") }
            try f.handle.close()
            phone.received.append((f.path, sha(f.url)))
            left -= 1
            if left == 0 { if phone.mood == .vanishes { close() } else { goodbye() } }
        }
        func sharing(_ v: ProtoMessage) throws {
            switch v.uint(1) {
            case 3:
                var trusted = false
                if let url = phone.scanned, let s = try v.message(4)?.data(4) {
                    let k = Data(base64URL: url.absoluteString.components(separatedBy: "#key=")[1])!
                    trusted = try P256.Signing.PublicKey(compressedRepresentation: k.dropFirst(2)).isValidSignature(.init(rawRepresentation: Data(s)), for: Data(auth))
                }
                phone.prompted = !trusted
                share(SharingFrame.pairedResult())
            case 1:
                let list = try v.message(2)!.messages(1)
                if list.contains(where: { ($0.uint(4) ?? 0) == 0 }) { close(); return }
                switch phone.mood {
                case .decline: answer(2); goodbye(); return
                case .full: answer(3); goodbye(); return
                case .silent: return
                default: break
                }
                for f in list {
                    let path = (f.string(7).map { $0 + "/" } ?? "") + f.string(1)!
                    let url = phone.folder.appendingPathComponent(path)
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                    files[f.int(3)!] = Incoming(path: path, size: f.uint(4)!, handle: try FileHandle(forWritingTo: url), url: url)
                }
                left = list.count
                answer(1)
            case 6: phone.sawCancel = true
            default: break
            }
        }
    }
}

struct Outcome { var error: DropError?, events: [String] = [], pin = "", last: UInt64 = 0 }

func send(_ entries: [(URL, String, String?)], to phone: SimulatedPhone, invite: QuickShareInvite? = nil, patience: QuickShareSender.Patience? = nil, cancelAt: UInt64? = nil) async -> Outcome {
    var r = Outcome()
    let lock = NSLock()
    do {
        let files = try entries.map { try DropSendFile(url: $0.0, name: $0.1, folder: $0.2) }
        let link = try await TCPLink.connect(to: .hostPort(host: "127.0.0.1", port: .init(rawValue: phone.port)!), name: "phone", timeout: 4, queue: .init(label: "tcp"), refused: "refused")
        var cancel: () -> Void = {}
        let sender = QuickShareSender(link: link, name: "Ana’s Mac", files: files, invite: invite) { e in
            lock.lock(); defer { lock.unlock() }
            switch e {
            case .connecting: r.events.append("connecting")
            case .pin(let p): r.pin = p
            case .waitingForAcceptance: r.events.append("waiting")
            case .accepted: r.events.append("accepted")
            case .progress(let b): r.last = b; if let c = cancelAt, b >= c { cancel() }
            case .finished: r.events.append("finished")
            }
        }
        if let patience { sender.patience = patience }
        cancel = { sender.cancel() }
        try await sender.run()
    } catch { r.error = error as? DropError ?? .io("\(error)") }
    try? await Task.sleep(nanoseconds: 80_000_000) // let the phone see the end
    return lock.withLock { r }
}

func testSessions() async throws {
    print("Sending to a simulated phone")
    func phone(_ mood: SimulatedPhone.Mood = .accept) -> SimulatedPhone {
        let p = SimulatedPhone(folder: tmp.appendingPathComponent("phone-\(UUID().uuidString)")); p.mood = mood; return p
    }
    let small = makeFile("small.txt", size: 5), photo = makeFile("photo.jpg", size: 3_000_001), exact = makeFile("exact.bin", size: QuickShareSender.chunk * 2)

    var p = phone()
    var r = await send([(small, "Résumé – 日本語.txt", nil), (photo, "photo.jpg", "Trip/Day 1"), (exact, "exact.bin", nil)], to: p)
    check(r.error == nil && r.events == ["connecting", "waiting", "accepted", "finished"], "three files, in order: \(r.events.joined(separator: ", "))")
    check(p.received.map(\.path) == ["Résumé – 日本語.txt", "Trip/Day 1/photo.jpg", "exact.bin"] && p.received.map(\.sha) == [small, photo, exact].map(sha), "names, folders and every byte arrive")
    check(r.pin == p.pin && r.pin.count == 4, "both sides show the same PIN")
    check(r.last == 5 + 3_000_001 + UInt64(QuickShareSender.chunk) * 2, "progress ends on the full size")
    check(p.earlyMessages == 0, "nothing is sent before the phone is ready for it")
    check(p.macName == "Ana’s Mac", "the phone sees the Mac's name")
    check(p.prompted, "a phone that didn't scan asks first")

    let invite = QuickShareInvite()
    p = phone(); p.scanned = invite.url
    r = await send([(small, "a.txt", nil)], to: p, invite: invite)
    check(r.error == nil && !p.prompted, "a phone that scanned the code trusts this Mac")
    p = phone(); p.scanned = QuickShareInvite().url
    r = await send([(small, "a.txt", nil)], to: p, invite: invite)
    check(p.prompted, "a phone that scanned another code still asks")

    print("When it goes wrong")
    for (mood, expect, what) in [
        (.decline, .declined, "declined on the phone"),
        (.full, .refused("There isn't enough space on the phone."), "no space left"),
        (.cancels(after: 1_000_000), .refused("Stopped on the phone."), "stopped on the phone halfway"),
        (.drops(after: 1_000_000), .io("The connection to the phone dropped."), "phone drops off halfway"),
        (.vanishes, .io("The phone left before confirming. Check whether the files arrived."), "no goodbye, so not reported as sent"),
        (.tampers, .security("a message was altered on the way"), "altered messages end the session"),
        (.badKey, .security("invalid public key"), "a key that isn't on the curve"),
    ] as [(SimulatedPhone.Mood, DropError, String)] {
        p = phone(mood)
        r = await send([(photo, "photo.jpg", nil)], to: p)
        check(r.error == expect && !r.events.contains("finished"), "\(what)\(r.error == expect ? "" : " — got \(String(describing: r.error))")")
    }
    let hurry = QuickShareSender.Patience(reply: 0.6, accept: 0.6, goodbye: 0.6)
    p = phone(.silent); r = await send([(small, "a.txt", nil)], to: p, patience: hurry)
    check(r.error == .timedOut("Nobody accepted on the phone.") && p.sawCancel, "nobody accepts, and the phone's prompt goes away")
    p = phone(.mute); r = await send([(small, "a.txt", nil)], to: p, patience: hurry)
    check(r.error == .timedOut("The phone didn't answer in time."), "a phone that goes quiet")
    p = phone(); r = await send([(makeFile("film.mov", size: 60_000_000), "film.mov", nil)], to: p, cancelAt: 1)
    check(r.error == .cancelled && p.sawCancel && p.received.isEmpty, "cancelled on the Mac, and the phone is told")
    p = phone(); p.stop(); r = await send([(small, "a.txt", nil)], to: p)
    check(r.error != nil, "nobody listening")

    print("Finding phones")
    let owner = QuickShareInvite()
    let shown = SimulatedPhone(folder: tmp, advert: ("Tst1", QuickShareAdvert(name: "Veylit Test Phone", kind: .phone, qrData: owner.token).bytes))
    let finder = QuickShareDiscovery(includeThisMac: true), box = Box()
    finder.onChange = { box.set($0) }
    finder.start()
    let found = await until(5) { box.get().contains { $0.id == "Tst1" } }
    let seen = box.get().first { $0.id == "Tst1" }
    check(found && seen?.advert.name == "Veylit Test Phone" && seen.flatMap { owner.match($0.advert) } == .visible, "found over Bonjour, and recognised by its code")
    if let seen {
        let link = try await TCPLink.connect(to: seen.endpoint, name: "phone", timeout: 4, queue: .init(label: "tcp"), refused: "refused")
        try await QuickShareSender(link: link, name: "Mac", files: [try DropSendFile(url: small, name: "found.txt")]) { _ in }.run()
        check(shown.received.map(\.path) == ["found.txt"], "sent to the address it was found at")
    }
    shown.stop()
    let gone = await until(5) { !box.get().contains { $0.id == "Tst1" } }
    check(gone, "gone from the list when it leaves")
    finder.stop()
}
final class Box: @unchecked Sendable {
    private let lock = NSLock(); private var v: [QuickShareDiscovery.Found] = []
    func set(_ n: [QuickShareDiscovery.Found]) { lock.lock(); v = n; lock.unlock() }
    func get() -> [QuickShareDiscovery.Found] { lock.lock(); defer { lock.unlock() }; return v }
}
func until(_ seconds: Double, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if done() { return true }; try? await Task.sleep(nanoseconds: 50_000_000) }
    return done()
}

/// VEYLIT_BIG_GB=5 makes it a longer one.
func testBig() async {
    let gb = Double(ProcessInfo.processInfo.environment["VEYLIT_BIG_GB"] ?? "1") ?? 1
    print("A \(gb) GB file")
    let big = makeFile("big.bin", size: Int(gb * 1_000_000_000)), p = SimulatedPhone(folder: tmp.appendingPathComponent("big"))
    let before = footprintMB(), start = Date()
    var peak = before
    let watch = Task { while !Task.isCancelled { peak = max(peak, footprintMB()); try? await Task.sleep(nanoseconds: 20_000_000) } }
    let r = await send([(big, "big.bin", nil)], to: p)
    watch.cancel()
    let seconds = Date().timeIntervalSince(start)
    check(r.error == nil && p.received.first?.sha == sha(big), "arrives intact (\(Int(gb * 1000 / seconds)) MB/s, both ends on this Mac)")
    check(peak - before < 80, "memory stays flat: +\(Int(peak - before)) MB, sender and phone together")
}

func testModel() async throws {
    print("Folders, help and saved data")
    let root = tmp.appendingPathComponent("Trip")
    _ = makeFile("Trip/b.txt", size: 3); _ = makeFile("Trip/Day 1/a.txt", size: 3); _ = makeFile("Trip/.DS_Store", size: 3)
    check(DropFolder.entries(of: root)?.map { "\($0.folder!)/\($0.url.lastPathComponent)" } == ["Trip/b.txt", "Trip/Day 1/a.txt"], "a folder goes as its files, without .DS_Store")
    check(DropFolder.entries(of: root, limit: 1) == nil, "too many files go as a .zip")
    let empty = makeFile("Trip/empty", size: 0)
    check(DropFolder.entries(of: root) == nil, "so does a folder with an empty file")
    try FileManager.default.removeItem(at: empty)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Nothing"), withIntermediateDirectories: true)
    check(DropFolder.entries(of: root) == nil, "or an empty folder")
    try FileManager.default.removeItem(at: root.appendingPathComponent("Nothing"))
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "/etc/hosts")
    check(DropFolder.entries(of: root) == nil, "or a link, which is never followed")
    _ = makeFile("Tool.app/Contents/x", size: 3)
    check(DropFolder.entries(of: tmp.appendingPathComponent("Tool.app")) == nil, "or an app")

    typealias T = DropTrouble
    check(T.from(DropError.unreachable(""), method: .quickShare, during: .connecting) == .unreachable && T.from(DropError.timedOut(""), method: .quickShare, during: .waiting) == .declined
          && T.from(DropError.io(""), method: .quickShare, during: .sending) == .dropped, "help fits what went wrong")
    check(T.from(DropError.refused("full"), method: .quickShare, during: .waiting) == nil, "and stays away when the message says it all")
    check(T.from(DropError.refused(""), method: .wifi, during: .waiting) == .refused && T.from(DropError.io(""), method: .wifi, during: .sending) == nil, "PCs keep the help they had")
    let all: [T] = [.setup, .notFound, .unreachable, .refused, .declined, .dropped]
    check(all.allSatisfy { t in t.steps(on: .android).count == 3 && !(t.title(on: .android) + t.steps(on: .android).map { $0.title + $0.detail(on: .android) }.joined()).contains("PC") }, "phone help never talks about a PC")

    let old = #"[{"id":"pc:desk","name":"Desk","cdpType":9,"lastMethod":"wifi","lastUsed":700000000,"lastIP":"10.0.0.2"}]"#
    let saved = try JSONDecoder().decode([RememberedDevice].self, from: Data(old.utf8))
    check(saved[0].symbol == "desktopcomputer" && saved[0].kind == "Windows PC" && !saved[0].isPhone, "PCs remembered by older versions still load")
    let endpoint = NWEndpoint.hostPort(host: "10.0.0.9", port: 1)
    let one = DropDevice(phone: "aaaa", name: "Pixel", kind: .phone, endpoint: endpoint), two = DropDevice(phone: "bbbb", name: "Pixel", kind: .phone, endpoint: endpoint)
    check(one.id != two.id && one.memoryKey == two.memoryKey && one.memoryKey != DropDevice.key("Pixel"), "a phone is remembered by name, not by its passing ID")
    let code = QuickShareInvite()
    func sighting(_ id: String, scanned: Bool = false) -> QuickShareDiscovery.Found { .init(id: id, advert: QuickShareAdvert(name: "Pixel", kind: .phone, qrData: scanned ? code.token : nil), endpoint: endpoint) }
    var silent = SilentPhones()
    func listed(_ f: [QuickShareDiscovery.Found]) -> [String] { silent.filter(f) { code.match($0) != nil }.map(\.id) }
    silent.add("aaaa")
    check(listed([sighting("aaaa"), sighting("bbbb")]) == ["bbbb"] && listed([sighting("aaaa")]).isEmpty, "a phone that didn't answer drops off the list")
    check(listed([]).isEmpty && listed([sighting("aaaa")]) == ["aaaa"], "and returns when it announces itself again")
    silent.add("aaaa")
    check(listed([sighting("aaaa", scanned: true)]) == ["aaaa"], "or as soon as it scans a code")
    let plans = await MainActor.run { [DropModel.shared.plan(for: one, forced: nil), DropModel.shared.plan(for: one, forced: .bluetooth)] }
    check(plans == [[.quickShare], []], "phones only ever go through Quick Share")
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--receive") {
    let phone = SimulatedPhone(folder: URL(fileURLWithPath: args[i + 1]), port: UInt16(args[i + 2])!)
    if args.contains("--silent") { phone.mood = .silent }
    if args.contains("--decline") { phone.mood = .decline }
    print("listening on \(phone.port)"); dispatchMain()
}
Task {
    let only = args.firstIndex(of: "--only").map { args[$0 + 1] }
    func on(_ part: String) -> Bool { only == nil || only == part }
    do {
        if on("bytes") { try testBytes() }
        if on("sessions") { try await testSessions() }
        if on("big") { await testBig() }
        if on("model") { try await testModel() }
    } catch { check(false, "unexpected: \(error)") }
    try? FileManager.default.removeItem(at: tmp)
    print(failures == 0 ? "All Quick Share tests passed" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
dispatchMain()
