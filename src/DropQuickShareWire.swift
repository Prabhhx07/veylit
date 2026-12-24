// Veylit Drop — wire formats for Android's Quick Share.
//
// Quick Share (once "Nearby Share") is a stack of small protocols, each
// wrapped in the next: sharing frames → payload chunks → offline frames →
// device-to-device messages → signed and encrypted "secure messages" → TCP
// with a length prefix. This file holds the byte-level pieces: Protocol
// Buffers, the UKEY2 key exchange, the encryption, the advert a phone
// publishes over Bonjour, and the QR code that makes a phone show itself.
//
// Written from Google's own definitions (github.com/google/nearby and
// github.com/google/ukey2, Apache-2.0) and the protocol notes of NearDrop
// (public domain). No code was copied and there is nothing to link: the few
// messages Veylit needs are encoded here by hand.

import Foundation
import CryptoKit
import CommonCrypto

// MARK: - Protocol Buffers

/// Writes the handful of protobuf field kinds Quick Share uses.
struct ProtoWriter {
    var bytes: [UInt8] = []
    init(capacity: Int = 64) { bytes.reserveCapacity(capacity) }

    static func varint(_ value: UInt64, into out: inout [UInt8]) {
        var v = value
        while v >= 0x80 { out.append(UInt8(truncatingIfNeeded: v) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }
    static func varintSize(_ v: UInt64) -> Int { v == 0 ? 1 : (70 - v.leadingZeroBitCount) / 7 }

    mutating func uint(_ field: Int, _ v: UInt64) {
        Self.varint(UInt64(field) << 3, into: &bytes)
        Self.varint(v, into: &bytes)
    }
    /// int32 and int64 alike: negative numbers go out as 64-bit two's complement.
    mutating func int(_ field: Int, _ v: Int64) { uint(field, UInt64(bitPattern: v)) }
    mutating func bool(_ field: Int, _ v: Bool) { uint(field, v ? 1 : 0) }
    mutating func data(_ field: Int, _ b: [UInt8]) { header(field, length: b.count); bytes += b }
    mutating func string(_ field: Int, _ s: String) { data(field, Array(s.utf8)) }
    mutating func message(_ field: Int, _ build: (inout ProtoWriter) -> Void) {
        var w = ProtoWriter()
        build(&w)
        data(field, w.bytes)
    }
    /// Tag and length of a field whose `length` bytes the caller appends next.
    mutating func header(_ field: Int, length: Int) {
        Self.varint(UInt64(field) << 3 | 2, into: &bytes)
        Self.varint(UInt64(length), into: &bytes)
    }
    /// How many bytes `header` plus its contents take.
    static func size(_ field: Int, length: Int) -> Int { varintSize(UInt64(field) << 3 | 2) + varintSize(UInt64(length)) + length }
}

/// A decoded protobuf message. Unknown fields are kept but never trusted: every
/// length is checked against what's left, and nesting is only followed on request.
struct ProtoMessage {
    private enum Value { case number(UInt64), data(ArraySlice<UInt8>) }
    private var fields: [(field: Int, value: Value)] = []
    static let maxFields = 4096

    init(_ bytes: [UInt8]) throws { try self.init(bytes[...]) }
    init(_ b: ArraySlice<UInt8>) throws {
        var i = b.startIndex
        func varint() throws -> UInt64 {
            var v: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 70, by: 7) {
                guard i < b.endIndex else { throw DropError.truncated }
                let byte = b[i]; i += 1
                guard shift < 63 || byte <= 1 else { break }
                v |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return v }
            }
            throw DropError.malformed("number")
        }
        while i < b.endIndex {
            let tag = try varint()
            guard tag >> 3 > 0, tag >> 3 < 1 << 29, fields.count < Self.maxFields else { throw DropError.malformed("field") }
            let field = Int(tag >> 3)
            switch tag & 7 {
            case 0: fields.append((field, .number(try varint())))
            case 2:
                let n = try varint()
                guard n <= UInt64(b.endIndex - i) else { throw DropError.truncated }
                fields.append((field, .data(b[i..<i + Int(n)]))); i += Int(n)
            case 1, 5: // Fixed-width numbers: nothing Veylit reads uses them.
                let n = tag & 7 == 1 ? 8 : 4
                guard b.endIndex - i >= n else { throw DropError.truncated }
                i += n
            default: throw DropError.malformed("field type")
            }
        }
    }

    // As protobuf asks, the last value wins when a field repeats.
    func uint(_ field: Int) -> UInt64? {
        for f in fields.reversed() where f.field == field { if case .number(let v) = f.value { return v } }
        return nil
    }
    func int(_ field: Int) -> Int64? { uint(field).map { Int64(bitPattern: $0) } }
    func bool(_ field: Int) -> Bool { (uint(field) ?? 0) != 0 }
    func slice(_ field: Int) -> ArraySlice<UInt8>? {
        for f in fields.reversed() where f.field == field { if case .data(let d) = f.value { return d } }
        return nil
    }
    func data(_ field: Int) -> [UInt8]? { slice(field).map(Array.init) }
    func string(_ field: Int) -> String? { slice(field).map { String(decoding: $0, as: UTF8.self) } }
    func message(_ field: Int) throws -> ProtoMessage? { try slice(field).map { try ProtoMessage($0) } }
    func messages(_ field: Int) throws -> [ProtoMessage] {
        try fields.compactMap { f in
            guard f.field == field, case .data(let d) = f.value else { return nil }
            return try ProtoMessage(d)
        }
    }
}

// MARK: - TCP framing

/// Splits a byte stream into messages with a 4-byte big-endian length.
struct LengthFramer {
    /// Quick Share's own limit is 1 MB; anything longer is a broken stream.
    static let maxFrame = 1 << 20
    private var buffer: [UInt8] = []

    static func prefix(_ count: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: count >> (24 - 8 * $0)) } }

    mutating func push(_ bytes: [UInt8]) throws -> [[UInt8]] {
        buffer += bytes
        var out: [[UInt8]] = [], at = 0
        while buffer.count - at >= 4 {
            let n = buffer[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n <= Self.maxFrame else { throw DropError.malformed("message length") }
            guard buffer.count - at - 4 >= n else { break }
            out.append(Array(buffer[at + 4..<at + 4 + n]))
            at += 4 + n
        }
        if at > 0 { buffer.removeFirst(at) }
        return out
    }
}

// MARK: - UKEY2 key exchange

enum QuickShareKeys {
    static func hkdf(_ key: [UInt8], salt: [UInt8], info: [UInt8], count: Int = 32) -> [UInt8] {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt, info: info, outputByteCount: count).withUnsafeBytes(Array.init)
    }
    static func random(_ count: Int) -> [UInt8] {
        var system = SystemRandomNumberGenerator() // the kernel's, safe for keys
        return (0..<count).map { _ in system.next() }
    }

    /// `securemessage.GenericPublicKey`. Coordinates are two's complement, so
    /// one with its top bit set gets a zero byte in front.
    static func encode(_ key: P256.KeyAgreement.PublicKey) -> [UInt8] {
        let raw = Array(key.rawRepresentation)
        func signed(_ c: ArraySlice<UInt8>) -> [UInt8] {
            var c = Array(c.drop { $0 == 0 })
            if c.isEmpty || c[0] & 0x80 != 0 { c.insert(0, at: 0) }
            return c
        }
        var w = ProtoWriter(capacity: 80)
        w.uint(1, 1) // EC_P256
        w.message(2) { $0.data(1, signed(raw[..<32])); $0.data(2, signed(raw[32...])) }
        return w.bytes
    }

    static func decode(_ bytes: [UInt8]) throws -> P256.KeyAgreement.PublicKey {
        let m = try ProtoMessage(bytes)
        guard m.uint(1) == 1, let point = try m.message(2), let x = point.data(1), let y = point.data(2) else { throw DropError.security("invalid public key") }
        func fixed(_ c: [UInt8]) throws -> [UInt8] {
            let c = Array(c.drop { $0 == 0 })
            guard c.count <= 32 else { throw DropError.security("invalid public key") }
            return [UInt8](repeating: 0, count: 32 - c.count) + c
        }
        guard let key = try? P256.KeyAgreement.PublicKey(rawRepresentation: fixed(x) + fixed(y)) else { throw DropError.security("invalid public key") }
        return key
    }

    /// The four digits both screens show, so people can compare them.
    static func pin(_ auth: [UInt8]) -> String {
        var hash = 0, multiplier = 1
        for b in auth {
            hash = (hash + Int(Int8(bitPattern: b)) * multiplier) % 9973
            multiplier = multiplier * 31 % 9973
        }
        return String(format: "%04d", abs(hash))
    }
}

/// The Mac's side of UKEY2. It commits to its key before seeing the phone's,
/// so nobody in between can pick a key that makes both PINs match.
struct Ukey2Client {
    enum Message { static let alert: UInt64 = 1, clientInit: UInt64 = 2, serverInit: UInt64 = 3, clientFinish: UInt64 = 4 }
    static let nextProtocol = "AES_256_CBC-HMAC_SHA256"
    static let p256SHA512: UInt64 = 100

    let clientInit: [UInt8]
    let clientFinish: [UInt8]
    private let key: P256.KeyAgreement.PrivateKey

    init(key: P256.KeyAgreement.PrivateKey = .init(), random: [UInt8] = QuickShareKeys.random(32)) {
        self.key = key
        let finish = Self.wrap(Message.clientFinish) { $0.data(1, QuickShareKeys.encode(key.publicKey)) }
        clientFinish = finish
        clientInit = Self.wrap(Message.clientInit) { w in
            w.uint(1, 1) // version
            w.data(2, random)
            w.message(3) { $0.uint(1, Ukey2Client.p256SHA512); $0.data(2, Array(SHA512.hash(data: finish))) }
            w.string(4, Ukey2Client.nextProtocol)
        }
    }

    static func wrap(_ type: UInt64, _ build: (inout ProtoWriter) -> Void) -> [UInt8] {
        var w = ProtoWriter(capacity: 160)
        w.uint(1, type)
        w.message(2, build)
        return w.bytes
    }

    struct Secrets { let auth: [UInt8], next: [UInt8] }

    /// Checks the phone's reply and derives the shared secrets.
    func secrets(serverInit raw: [UInt8]) throws -> Secrets {
        let outer = try ProtoMessage(raw)
        if outer.uint(1) == Message.alert { throw DropError.refused("The phone couldn't agree on encryption with this Mac.") }
        guard outer.uint(1) == Message.serverInit, let m = try outer.message(2) else { throw DropError.malformed("key exchange") }
        guard m.uint(1) == 1, m.data(2)?.count == 32, m.uint(3) == Self.p256SHA512, let pub = m.data(4) else { throw DropError.security("unsupported key exchange") }
        // This is also where a point that isn't on the curve gets turned away.
        guard let shared = try? key.sharedSecretFromKeyAgreement(with: QuickShareKeys.decode(pub)) else { throw DropError.security("invalid public key") }
        let secret = shared.withUnsafeBytes { Array(SHA256.hash(data: Data($0))) }
        return Self.derive(secret, transcript: clientInit + raw)
    }

    static func derive(_ secret: [UInt8], transcript: [UInt8]) -> Secrets {
        Secrets(auth: QuickShareKeys.hkdf(secret, salt: Array("UKEY2 v1 auth".utf8), info: transcript),
                next: QuickShareKeys.hkdf(secret, salt: Array("UKEY2 v1 next".utf8), info: transcript))
    }
}

// MARK: - Secure messages

/// Seals and opens the encrypted messages: AES-256-CBC, then HMAC-SHA256 over
/// everything. Both directions count their messages, so one can't be replayed,
/// dropped or swapped without the other side noticing.
final class QuickShareCipher {
    private let encryptKey, decryptKey: [UInt8]
    private let signKey, verifyKey: SymmetricKey
    private var sent: Int32 = 0
    private var received: Int32 = 0

    init(next: [UInt8], isClient: Bool = true) {
        let d2dSalt = Array(SHA256.hash(data: Data("D2D".utf8))), messageSalt = Array(SHA256.hash(data: Data("SecureMessage".utf8)))
        func pair(_ side: String) -> (encrypt: [UInt8], sign: SymmetricKey) {
            let base = QuickShareKeys.hkdf(next, salt: d2dSalt, info: Array(side.utf8))
            return (QuickShareKeys.hkdf(base, salt: messageSalt, info: Array("ENC:2".utf8)),
                    SymmetricKey(data: QuickShareKeys.hkdf(base, salt: messageSalt, info: Array("SIG:1".utf8))))
        }
        let mine = pair(isClient ? "client" : "server"), theirs = pair(isClient ? "server" : "client")
        encryptKey = mine.encrypt; signKey = mine.sign
        decryptKey = theirs.encrypt; verifyKey = theirs.sign
    }

    func seal(_ frame: [UInt8]) throws -> [UInt8] {
        try seal(prefix: frame, bodyCount: 0) { _ in }
    }

    /// Seals `prefix` followed by `bodyCount` bytes that `fill` writes in place,
    /// so a file goes from disk to ciphertext with one buffer on each side.
    /// Returns a whole TCP frame, length included.
    func seal(prefix: [UInt8], bodyCount: Int, iv: [UInt8] = QuickShareKeys.random(kCCBlockSizeAES128), fill: (UnsafeMutableRawBufferPointer) throws -> Void) throws -> [UInt8] {
        sent += 1
        // DeviceToDeviceMessage { sequence_number = 2, message = 1 }
        var plain = ProtoWriter(capacity: prefix.count + bodyCount + 24)
        plain.int(2, Int64(sent))
        plain.header(1, length: prefix.count + bodyCount)
        plain.bytes += prefix
        let at = plain.bytes.count
        plain.bytes.append(contentsOf: repeatElement(0, count: bodyCount))
        try plain.bytes.withUnsafeMutableBytes { try fill(UnsafeMutableRawBufferPointer(rebasing: $0[at...])) }

        // HeaderAndBody { header = 1, body = 2 }
        let cipherCount = (plain.bytes.count / kCCBlockSizeAES128 + 1) * kCCBlockSizeAES128
        var signed = ProtoWriter(capacity: 64)
        signed.message(1) { h in
            h.uint(1, 1)    // HMAC_SHA256
            h.uint(2, 2)    // AES_256_CBC
            h.data(5, iv)
            h.data(6, Self.metadata)
        }
        signed.header(2, length: cipherCount)

        // SecureMessage { header_and_body = 1, signature = 2 }
        let signedCount = signed.bytes.count + cipherCount
        let total = ProtoWriter.size(1, length: signedCount) + ProtoWriter.size(2, length: 32)
        var out = ProtoWriter(capacity: total + 4)
        out.bytes += LengthFramer.prefix(total)
        out.header(1, length: signedCount)
        let start = out.bytes.count
        out.bytes += signed.bytes
        let body = out.bytes.count
        out.bytes.append(contentsOf: repeatElement(0, count: cipherCount))
        let mac: [UInt8] = try out.bytes.withUnsafeMutableBytes { raw in
            var n = 0
            let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), encryptKey, encryptKey.count, iv,
                                 plain.bytes, plain.bytes.count, raw.baseAddress! + body, cipherCount, &n)
            guard status == kCCSuccess, n == cipherCount else { throw DropError.security("encryption failed") }
            return Array(HMAC<SHA256>.authenticationCode(for: UnsafeRawBufferPointer(rebasing: raw[start...]), using: signKey))
        }
        out.data(2, mac)
        return out.bytes
    }

    /// Checks the signature first, then decrypts, then checks the count.
    func open(_ message: [UInt8]) throws -> [UInt8] {
        let outer = try ProtoMessage(message)
        guard let signed = outer.slice(1), let mac = outer.slice(2), mac.count == 32,
              signed.withUnsafeBytes({ HMAC<SHA256>.isValidAuthenticationCode(Data(mac), authenticating: $0, using: verifyKey) })
        else { throw DropError.security("a message was altered on the way") }
        let inner = try ProtoMessage(signed)
        guard let header = try inner.message(1), let body = inner.data(2), header.uint(1) == 1, header.uint(2) == 2,
              let iv = header.data(5), iv.count == kCCBlockSizeAES128, !body.isEmpty, body.count % kCCBlockSizeAES128 == 0
        else { throw DropError.malformed("encrypted message") }
        var plain = [UInt8](repeating: 0, count: body.count)
        var n = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), decryptKey, decryptKey.count, iv,
                             body, body.count, &plain, plain.count, &n)
        guard status == kCCSuccess else { throw DropError.security("decryption failed") }
        let d2d = try ProtoMessage(plain[..<n])
        received += 1
        guard d2d.int(2) == Int64(received), let frame = d2d.data(1) else { throw DropError.security("messages arrived out of order") }
        return frame
    }

    /// GcmMetadata { type = DEVICE_TO_DEVICE_MESSAGE, version = 1 }
    private static let metadata: [UInt8] = { var w = ProtoWriter(); w.uint(1, 13); w.uint(2, 1); return w.bytes }()
}

// MARK: - Frames

/// Messages of the connection layer ("offline frames").
enum OfflineFrame {
    enum Kind { static let connectionRequest: UInt64 = 1, connectionResponse: UInt64 = 2, payload: UInt64 = 3, upgrade: UInt64 = 4, keepAlive: UInt64 = 5, disconnection: UInt64 = 6 }
    enum PayloadKind { static let bytes: UInt64 = 1, file: UInt64 = 2 }
    static let wifiLAN: UInt64 = 5

    /// OfflineFrame { version = V1, v1 { type, <field> { … } } }
    private static func make(_ type: UInt64, field: Int, _ build: (inout ProtoWriter) -> Void) -> [UInt8] {
        var w = ProtoWriter()
        w.uint(1, 1)
        w.message(2) { $0.uint(1, type); $0.message(field, build) }
        return w.bytes
    }

    static func connectionRequest(endpointID: String, name: String, info: [UInt8]) -> [UInt8] {
        make(Kind.connectionRequest, field: 2) { w in
            w.string(1, endpointID)
            w.string(2, name)
            w.int(4, Int64(Int32.random(in: .min ... .max)))
            w.uint(5, wifiLAN)  // the only medium a Mac can offer
            w.data(6, info)
            w.uint(8, UInt64(QuickShareSender.keepAlive * 1000))
            w.uint(9, UInt64(QuickShareSender.silence * 1000))
        }
    }
    static func connectionAccepted() -> [UInt8] {
        make(Kind.connectionResponse, field: 3) { w in
            w.uint(1, 0)
            w.uint(3, 1)                    // ACCEPT
            w.message(4) { $0.uint(1, 4) }  // Apple
        }
    }
    static func keepAlive(ack: Bool, sequence: UInt64) -> [UInt8] {
        make(Kind.keepAlive, field: 6) { $0.bool(1, ack); $0.uint(2, sequence) }
    }
    static func disconnection(ack: Bool = false) -> [UInt8] {
        make(Kind.disconnection, field: 7) { w in if ack { w.bool(1, true); w.bool(2, true) } }
    }
    static func upgradeFailed(medium: UInt64) -> [UInt8] {
        make(Kind.upgrade, field: 5) { w in w.uint(1, 5); w.message(2) { $0.uint(1, medium) } }
    }
    static func payloadCancelled(id: Int64, kind: UInt64, total: UInt64, offset: UInt64) -> [UInt8] {
        make(Kind.payload, field: 4) { w in
            w.uint(1, 2) // CONTROL
            w.message(2) { $0.int(1, id); $0.uint(2, kind); $0.uint(3, total) }
            w.message(4) { $0.uint(1, 2); $0.uint(2, offset) }
        }
    }

    /// Everything of a payload chunk except its `count` body bytes, which must
    /// follow directly. The body is the last field of every message around it.
    static func chunkPrefix(id: Int64, kind: UInt64, total: UInt64, offset: UInt64, last: Bool, count: Int) -> [UInt8] {
        var head = ProtoWriter()
        head.uint(1, 1) // DATA
        head.message(2) { $0.int(1, id); $0.uint(2, kind); $0.uint(3, total); $0.bool(4, false) }
        var chunk = ProtoWriter()
        chunk.uint(1, last ? 1 : 0)
        chunk.uint(2, offset)
        if count > 0 { chunk.header(3, length: count) }
        let chunkCount = chunk.bytes.count + count
        let transferCount = head.bytes.count + ProtoWriter.size(3, length: chunkCount)
        var w = ProtoWriter(capacity: 96)
        w.uint(1, 1)
        w.header(2, length: ProtoWriter.varintSize(1 << 3) + 1 + ProtoWriter.size(4, length: transferCount))
        w.uint(1, Kind.payload)
        w.header(4, length: transferCount)
        w.bytes += head.bytes
        w.header(3, length: chunkCount)
        w.bytes += chunk.bytes
        return w.bytes
    }
}

/// Messages of the sharing layer: who's asking, what's offered, what was decided.
enum SharingFrame {
    enum Kind { static let introduction: UInt64 = 1, response: UInt64 = 2, pairedKey: UInt64 = 3, pairedResult: UInt64 = 4, cancel: UInt64 = 6 }
    enum Answer { static let accept: UInt64 = 1, reject: UInt64 = 2, noSpace: UInt64 = 3, unsupported: UInt64 = 4, timedOut: UInt64 = 5 }

    struct File { let id: Int64, name: String, size: UInt64, mime: String, folder: String? }

    private static func make(_ type: UInt64, _ build: (inout ProtoWriter) -> Void = { _ in }) -> [UInt8] {
        var w = ProtoWriter()
        w.uint(1, 1)
        w.message(2) { $0.uint(1, type); build(&$0) }
        return w.bytes
    }

    /// Veylit has no Google account, so the identity fields are random and the
    /// phone files the Mac under "someone nearby". After a scanned QR code, the
    /// signature proves this is the Mac that showed it.
    static func pairedKey(signature: [UInt8]?) -> [UInt8] {
        make(Kind.pairedKey) { w in
            w.message(4) { m in
                m.data(1, QuickShareKeys.random(72))
                m.data(2, QuickShareKeys.random(6))
                if let signature { m.data(4, signature) }
            }
        }
    }
    static func pairedResult() -> [UInt8] { make(Kind.pairedResult) { $0.message(5) { $0.uint(1, 3) } } } // UNABLE
    static func cancel() -> [UInt8] { make(Kind.cancel) }
    static func introduction(_ files: [File]) -> [UInt8] {
        make(Kind.introduction) { w in
            w.message(2) { intro in
                for f in files {
                    intro.message(1) { m in
                        m.string(1, f.name)
                        m.uint(2, type(mime: f.mime, name: f.name))
                        m.int(3, f.id)
                        m.uint(4, f.size)
                        m.string(5, f.mime)
                        m.int(6, f.id)
                        if let folder = f.folder { m.string(7, folder) }
                    }
                }
                intro.bool(6, true) // start_transfer
                intro.uint(8, 1)    // NEARBY_SHARE
            }
        }
    }

    /// Android picks the icon and the "Open" action from this.
    static func type(mime: String, name: String) -> UInt64 {
        if name.lowercased().hasSuffix(".apk") { return 3 }
        if mime.hasPrefix("image/") { return 1 }
        if mime.hasPrefix("video/") { return 2 }
        if mime.hasPrefix("audio/") { return 4 }
        if mime == "text/vcard" || mime == "text/x-vcard" { return 6 }
        if mime.hasPrefix("text/") || mime == "application/pdf" { return 5 }
        return 0
    }
}

// MARK: - Adverts

/// What a device says about itself: in its Bonjour record, and in the first
/// message of a connection.
struct QuickShareAdvert: Equatable {
    enum Kind: Int, Codable {
        case unknown = 0, phone, tablet, laptop, car, foldable, headset
        var label: String {
            switch self {
            case .unknown: return "Device"
            case .phone: return "Android phone"
            case .tablet: return "Android tablet"
            case .laptop: return "Laptop"
            case .car: return "Car"
            case .foldable: return "Android foldable"
            case .headset: return "Android headset"
            }
        }
        var symbol: String {
            switch self {
            case .unknown, .phone: return "smartphone"
            case .tablet, .foldable: return "ipad"
            case .laptop: return "laptopcomputer"
            case .car: return "car"
            case .headset: return "visionpro"
            }
        }
    }

    /// Nil when the device is hidden; then only a QR code's owner can read it.
    var name: String?
    var kind: Kind
    var qrData: [UInt8]?

    init(name: String?, kind: Kind, qrData: [UInt8]? = nil) { self.name = name; self.kind = kind; self.qrData = qrData }

    init?(_ b: [UInt8]) {
        guard b.count >= 17, b[0] >> 5 <= 1 else { return nil }
        kind = Kind(rawValue: Int(b[0] >> 1 & 7)) ?? .unknown
        var i = 17
        if b[0] & 0x10 == 0 {
            guard i < b.count, b[i] > 0, b.count - i - 1 >= Int(b[i]) else { return nil }
            name = Self.clean(String(decoding: b[i + 1..<i + 1 + Int(b[i])], as: UTF8.self))
            guard name != nil else { return nil }
            i += 1 + Int(b[i])
        }
        // Extras: type, length, value.
        while b.count - i >= 2 {
            let n = Int(b[i + 1])
            guard b.count - i - 2 >= n else { break }
            if b[i] == 1 { qrData = Array(b[i + 2..<i + 2 + n]) }
            i += 2 + n
        }
    }

    var bytes: [UInt8] {
        var out = [UInt8(kind.rawValue << 1) | (name == nil ? 0x10 : 0)] + QuickShareKeys.random(16)
        if let name {
            var n = name
            while n.utf8.count > 255 { n.removeLast() }
            out.append(UInt8(n.utf8.count)); out += Array(n.utf8)
        }
        if let qrData { out += [1, UInt8(qrData.count)] + qrData }
        return out
    }

    /// Names come from strangers' devices: one line, no control or
    /// text-direction characters, and not too long.
    static func clean(_ raw: String) -> String? {
        let bad = CharacterSet.controlCharacters.union(.newlines).union(CharacterSet(charactersIn: "\u{200E}\u{200F}"))
            .union(CharacterSet(charactersIn: "\u{202A}"..."\u{202E}")).union(CharacterSet(charactersIn: "\u{2066}"..."\u{2069}"))
        let s = String(String.UnicodeScalarView(raw.unicodeScalars.filter { !bad.contains($0) })).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : String(s.prefix(64))
    }

    // MARK: Bonjour service names

    static let serviceType = "_FC9F5ED42C8A._tcp" // SHA-256("NearbySharing"), first 6 bytes
    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static func newEndpointID() -> String { String((0..<4).map { _ in alphabet.randomElement()! }) }

    static func serviceName(endpointID: String) -> String { Data([0x23] + Array(endpointID.utf8) + [0xFC, 0x9F, 0x5E, 0, 0]).base64URL }
    static func endpointID(serviceName: String) -> String? {
        guard let b = Data(base64URL: serviceName).map(Array.init), b.count >= 8, Array(b[5..<8]) == [0xFC, 0x9F, 0x5E] else { return nil }
        let id = b[1..<5]
        guard id.allSatisfy({ $0.isASCIIAlphanumeric }) else { return nil }
        return String(decoding: id, as: UTF8.self)
    }
}

// MARK: - QR code

/// A one-time code on the Mac's screen. Scanning it makes a phone show itself
/// on the network, marked so that only this Mac recognises it, and lets the
/// Mac prove it's the one that was scanned.
struct QuickShareInvite {
    let url: URL
    let token: [UInt8]
    private let key: P256.Signing.PrivateKey
    private let nameKey: SymmetricKey

    init(key: P256.Signing.PrivateKey = .init()) {
        self.key = key
        // Two bytes of version, then the compressed public key. Its first byte
        // says which of the two possible points is meant; with the wrong one the
        // signature below fails, and the phone asks for confirmation again.
        let payload = [0, 0] + Array(key.publicKey.compressedRepresentation)
        url = URL(string: "https://quickshare.google/qrcode#key=" + Data(payload).base64URL)!
        token = QuickShareKeys.hkdf(payload, salt: [], info: Array("advertisingContext".utf8), count: 16)
        nameKey = SymmetricKey(data: QuickShareKeys.hkdf(payload, salt: [], info: Array("encryptionKey".utf8), count: 16))
    }

    enum Match: Equatable { case visible, hidden(name: String) }

    /// Whether this device scanned the code. A visible one repeats the token; a
    /// hidden one encrypts its name so that only the code's owner can read it.
    func match(_ advert: QuickShareAdvert) -> Match? {
        guard let data = advert.qrData else { return nil }
        if data == token, advert.name != nil { return .visible }
        guard data.count > 28, let box = try? AES.GCM.SealedBox(combined: Data(data)),
              let plain = try? AES.GCM.open(box, using: nameKey, authenticating: Data(token)),
              let name = QuickShareAdvert.clean(String(decoding: plain, as: UTF8.self)) else { return nil }
        return .hidden(name: name)
    }

    /// r‖s over the session's secret, so it can't be replayed to another phone.
    func signature(auth: [UInt8]) -> [UInt8]? { (try? key.signature(for: Data(auth))).map { Array($0.rawRepresentation) } }
}

// MARK: - Helpers

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL s: String) {
        let b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: b + String(repeating: "=", count: (4 - b.count % 4) % 4))
    }
}

private extension UInt8 {
    var isASCIIAlphanumeric: Bool { (48...57).contains(self) || (65...90).contains(self) || (97...122).contains(self) }
}
