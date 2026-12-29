import Darwin
import Foundation

// Shared wire protocol, typed JSON value, error codes and Unix socket paths for RawBoy Desktop's MCP assistant.
// Foundation-only so `rawboy-mcp`, `RawBoyDesktop` and `RawBoyEngineTestsMac` all compile the exact same definitions.

enum AssistantPreferences {
    /** RawBoy Desktop's bundle identifier and UserDefaults suite. */
    static let suiteName = "app.rawboy.desktop"
    /** Off until the owner switches on *Let Claude edit* in Settings › Claude. */
    static let enabledKey = "desktop.assistant.enabled"
    /** Off by default: leaves free-text `note` out whenever Auto Cover is on or a clip has any cover. */
    static let describeFreelyKey = "desktop.assistant.describeFreely"
    /** Answer returned by the helper without starting the app while the switch is off. */
    static let offMessage = "Switch on *Let Claude edit* in RawBoy Desktop's Settings"

    /** Release builds have no Claude tab yet, so there the switch counts as off: nobody could see or change it. */
    #if DEBUG
    static let available = true
    #else
    static let available = false
    #endif

    static func isEnabled(suiteName: String = suiteName) -> Bool {
        guard available else { return false }
        CFPreferencesAppSynchronize(suiteName as CFString)
        return UserDefaults(suiteName: suiteName)?.bool(forKey: enabledKey) ?? false
    }
}

enum AssistantErrorCode: String, Codable, CaseIterable, Sendable {
    case invalid
    case not_found
    case stale
    case app_busy
    case off
    case not_allowed
    case needs_approval
    case unavailable
    case failed
}

struct AssistantError: Error, Codable, Equatable, Sendable {
    var code: AssistantErrorCode
    var message: String
    var allowed: [String]?

    init(code: AssistantErrorCode, message: String, allowed: [String]? = nil) {
        self.code = code
        self.message = message
        self.allowed = allowed
    }
}

/**
 * Strict JSON value that keeps booleans distinct from numbers (unlike `JSONSerialization`'s `NSNumber` bridging)
 * so argument validation can reject `true` where a number is expected.
 */
enum AssistantJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([AssistantJSON])
    case object([String: AssistantJSON])

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var intValue: Int? {
        if case .int(let i) = self { return i }
        return nil
    }

    /** Finite numeric value (accepts integer or floating-point JSON numbers, never booleans). */
    var doubleValue: Double? {
        switch self {
        case .double(let d) where d.isFinite: return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    var arrayValue: [AssistantJSON]? {
        if case .array(let a) = self { return a }
        return nil
    }

    var objectValue: [String: AssistantJSON]? {
        if case .object(let o) = self { return o }
        return nil
    }

    /** Rounds a time or numeric value to 3 decimal places, avoiding `-0.0`. */
    static func round3(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        let r = (value * 1000).rounded() / 1000
        return r == 0 ? 0 : r
    }

    static func seconds(_ value: Double) -> AssistantJSON {
        .double(round3(value))
    }
}

extension AssistantJSON: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([AssistantJSON].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: AssistantJSON].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }
}

struct AssistantRequest: Codable, Equatable, Sendable {
    var id: String
    var tool: String
    var arguments: [String: AssistantJSON]

    init(id: String, tool: String, arguments: [String: AssistantJSON] = [:]) {
        self.id = id
        self.tool = tool
        self.arguments = arguments
    }

    private enum CodingKeys: String, CodingKey { case id, tool, arguments }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        tool = try c.decode(String.self, forKey: .tool)
        arguments = try c.decodeIfPresent([String: AssistantJSON].self, forKey: .arguments) ?? [:]
    }
}

struct AssistantResponse: Codable, Equatable, Sendable {
    var id: String
    var result: AssistantJSON?
    var error: AssistantError?

    init(id: String, result: AssistantJSON) {
        self.id = id
        self.result = result
        self.error = nil
    }

    init(id: String, error: AssistantError) {
        self.id = id
        self.result = nil
        self.error = error
    }
}

enum AssistantWire {
    /** Maximum single JSON line on the Unix socket (32 MB). */
    static let maxMessageBytes = 32 * 1024 * 1024

    enum WireError: LocalizedError, Equatable {
        case messageTooLarge(Int)
        case invalidUTF8

        var errorDescription: String? {
            switch self {
            case .messageTooLarge(let n):
                return "Message size (\(n) bytes) exceeds the \(AssistantWire.maxMessageBytes) byte limit."
            case .invalidUTF8:
                return "Message is not valid UTF-8 JSON."
            }
        }
    }

    static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        if data.count + 1 > maxMessageBytes {
            throw WireError.messageTooLarge(data.count + 1)
        }
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        if data.count > maxMessageBytes {
            throw WireError.messageTooLarge(data.count)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    /** Writes all bytes of [data] to [fd], handling short writes and EINTR. Returns false on broken pipe / write error. */
    @discardableResult
    static func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }
}

enum AssistantSocketPath {
    /** macOS `sockaddr_un.sun_path` is 104 bytes including the NUL terminator. */
    static let sunPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

    enum PathError: LocalizedError, Equatable {
        case tooLong(bytes: Int, limit: Int)
        case directoryFailed(String)

        var errorDescription: String? {
            switch self {
            case .tooLong(let bytes, let limit):
                return "Assistant socket path is \(bytes) bytes, which must stay under \(limit) bytes for macOS Unix sockets."
            case .directoryFailed(let detail):
                return "Could not prepare Assistant socket folder: \(detail)"
            }
        }
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("RawBoy Desktop", isDirectory: true)
            .appendingPathComponent("Assistant", isDirectory: true)
    }

    static func socketURL(directory: URL, pid: pid_t) -> URL {
        directory.appendingPathComponent("\(pid).sock")
    }

    /** Validates that [url.path] fits inside `sockaddr_un.sun_path` (< 104 UTF-8 bytes). */
    @discardableResult
    static func validateSocketPath(_ url: URL) throws -> String {
        let path = url.path
        let count = path.utf8.count
        guard count < sunPathCapacity else {
            throw PathError.tooLong(bytes: count, limit: sunPathCapacity)
        }
        return path
    }

    /** Creates [directory] if needed and sets mode 0700. */
    static func ensureDirectory(_ directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            throw PathError.directoryFailed(error.localizedDescription)
        }
    }

    /** Builds a `sockaddr_un` for [path], failing if its length is not strictly under 104 bytes. */
    static func makeAddress(path: String) throws -> sockaddr_un {
        let bytes = Array(path.utf8)
        guard bytes.count < sunPathCapacity else {
            throw PathError.tooLong(bytes: bytes.count, limit: sunPathCapacity)
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: sunPathCapacity) { dst in
                for i in 0..<bytes.count { dst[i] = CChar(bitPattern: bytes[i]) }
                dst[bytes.count] = 0
            }
        }
        return addr
    }

    struct InstanceSocket: Equatable, Sendable {
        let pid: pid_t
        let id: String
        let url: URL
    }

    /** Whether somebody listens on [url]: after a crash another process may have the old one's number. */
    static func answers(_ url: URL) -> Bool {
        guard var addr = try? makeAddress(path: url.path) else { return false }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    /** Lists live `<pid>.sock` files in [directory], optionally removing sockets whose process no longer exists (`ESRCH`). */
    static func discoverSockets(in directory: URL, pruneDead: Bool = true) -> [InstanceSocket] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var live: [InstanceSocket] = []
        for name in names where name.hasSuffix(".sock") {
            let stem = String(name.dropLast(5))
            guard let pidValue = Int32(stem), pidValue > 0 else { continue }
            let url = directory.appendingPathComponent(name)
            if Darwin.kill(pidValue, 0) != 0 && errno == ESRCH {
                if pruneDead { _ = Darwin.unlink(url.path) }
                continue
            }
            live.append(InstanceSocket(pid: pidValue, id: stem, url: url))
        }
        return live.sorted { $0.pid < $1.pid }
    }
}
