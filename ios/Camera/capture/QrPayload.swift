import Foundation

/**
 * What a QR code holds, sorted by what tapping it in the viewfinder does: a link opens in the browser, a Wi-Fi
 * network's password is copied, a mailto:/tel:/sms:/geo: address goes to the app for it, text is copied.
 * Port of Android's `qr/QrPayload.kt` (keep the two in step).
 */
enum QrPayload: Equatable {
    case link(text: String, url: String, host: String)
    /** security: "WPA", "WEP", "SAE" or "" for an open network. */
    case wifi(text: String, ssid: String, password: String?, security: String, hidden: Bool)
    /** uri for the phone's own app: mail, phone, messages (with body) or maps. */
    case action(text: String, uri: String, label: String, verb: String, body: String?)
    case text(String)

    /** The code's text as read. */
    var text: String {
        switch self {
        case let .link(text, _, _), let .wifi(text, _, _, _, _), let .action(text, _, _, _, _), let .text(text): text
        }
    }

    /** The few words the viewfinder shows for the code. */
    var label: String {
        switch self {
        case let .link(_, _, host): host
        case let .wifi(_, ssid, _, _, _): "Wi-Fi \(ssid)"
        case let .action(_, _, label, _, _): label
        case let .text(text): Self.firstLine(text)
        }
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? text
        return line.count > labelLength ? String(line.prefix(labelLength - 1)) + "…" : line
    }

    /** What a tap does, as the bar says it. iOS lets no app join a network without an entitlement: Wi-Fi copies. */
    var verb: String {
        switch self {
        case .link: "Open"
        case let .wifi(_, _, password, _, _): password != nil ? "Copy password" : "Copy name"
        case let .action(_, _, _, verb, _): verb
        case .text: "Copy"
        }
    }

    private static let labelLength = 40

    static func parse(_ raw: String) -> QrPayload {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        for scheme in ["https", "http"] where lower.hasPrefix(scheme + "://") {
            let after = text.dropFirst(scheme.count + 3)
            let authority = String(after.prefix { $0 != "/" && $0 != "?" && $0 != "#" && !$0.isWhitespace })
            if !authority.isEmpty { return link(text, scheme, authority, String(after.dropFirst(authority.count))) }
        }
        // Printed as www.… without a scheme.
        if lower.hasPrefix("www."), !text.contains(where: \.isWhitespace) {
            let authority = String(text.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
            return link(text, "https", authority, String(text.dropFirst(authority.count)))
        }
        guard let colon = text.firstIndex(of: ":"), colon > text.startIndex else { return .text(text) }
        let scheme = text[..<colon].lowercased()
        let rest = String(text[text.index(after: colon)...])
        switch scheme {
        case "wifi":
            return wifi(text, rest) ?? .text(text)
        case "mailto":
            let address = String(rest.prefix { $0 != "?" })
            return address.trimmingCharacters(in: .whitespaces).isEmpty
                ? .text(text) : .action(text: text, uri: "mailto:\(rest)", label: address, verb: "Email", body: nil)
        case "tel":
            return rest.trimmingCharacters(in: .whitespaces).isEmpty
                ? .text(text) : .action(text: text, uri: "tel:\(rest)", label: rest, verb: "Call", body: nil)
        case "smsto", "sms":
            // SMSTO:number:message (the common QR form) and sms:number?body=message.
            let number = String(rest.prefix { $0 != ":" && $0 != "?" })
            var body: String?
            if scheme == "smsto", let c = rest.firstIndex(of: ":") {
                body = String(rest[rest.index(after: c)...])
            } else if let r = rest.range(of: "?body=") {
                body = String(rest[r.upperBound...])
            }
            if body?.isEmpty == true { body = nil }
            return number.trimmingCharacters(in: .whitespaces).isEmpty
                ? .text(text) : .action(text: text, uri: "smsto:\(number)", label: number, verb: "Message", body: body)
        case "geo":
            return rest.trimmingCharacters(in: .whitespaces).isEmpty
                ? .text(text) : .action(text: text, uri: "geo:\(rest)", label: "Location", verb: "Map", body: nil)
        default:
            return .text(text)
        }
    }

    /** Codes in QR's upper-case alphanumeric mode spell the scheme and host in capitals. */
    private static func link(_ text: String, _ scheme: String, _ authority: String, _ rest: String) -> QrPayload {
        let url = scheme.lowercased() + "://" + authority.lowercased() + rest
        // An address the phone can't read opens nothing: it is text to copy, not a site's name.
        guard let host = LinkHost.shown(url) else { return .text(text) }
        return .link(text: text, url: url, host: host)
    }

    /** `WIFI:T:WPA;S:name;P:password;H:true;;` in any field order; `\` escapes `;` `,` `:` `"` and itself. */
    private static func wifi(_ text: String, _ fields: String) -> QrPayload? {
        var values: [String: String] = [:]
        var key: String?
        var current = ""
        var escaped = false
        for c in fields {
            if escaped {
                current.append(c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else if c == ":" && key == nil {
                key = current.uppercased()
                current = ""
            } else if c == ";" {
                if let key, values[key] == nil { values[key] = current }
                key = nil
                current = ""
            } else {
                current.append(c)
            }
        }
        if let key, values[key] == nil { values[key] = current }
        guard let ssid = values["S"].map(unquote), !ssid.isEmpty else { return nil }
        let security: String = switch (values["T"] ?? "").uppercased() {
        case "", "NOPASS", "NONE": ""
        case "WPA2", "WPA": "WPA"
        case "WPA3": "SAE"
        case let t: t
        }
        let password = values["P"].map(unquote).flatMap { $0.isEmpty || security.isEmpty ? nil : $0 }
        return .wifi(text: text, ssid: ssid, password: password, security: security,
                     hidden: values["H"]?.lowercased() == "true")
    }

    private static func unquote(_ s: String) -> String {
        s.count >= 2 && s.hasPrefix("\"") && s.hasSuffix("\"") ? String(s.dropFirst().dropLast()) : s
    }
}

/**
 * The site a link really opens, as the bar shows it. Whatever stands before the domain is the link author's choice
 * ("login.bank.com.evil.io" belongs to evil.io), so the domain is told apart and is never cut.
 */
struct LinkHost: Equatable {
    /** What comes before the domain, with its last dot ("login.bank.com."), or "". */
    let subdomains: String
    /** The part somebody registered ("evil.io", "bbc.co.uk"), or a whole IP address. */
    let domain: String

    init(_ host: String) {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let isAddress = host.contains(":") || labels.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        var kept = 2
        if labels.count > 2, labels[labels.count - 1].count == 2, Self.sharedSecondLevels.contains(labels[labels.count - 2]) { kept = 3 }
        guard !isAddress, labels.count > kept else {
            subdomains = ""
            domain = host
            return
        }
        subdomains = labels.dropLast(kept).joined(separator: ".") + "."
        domain = labels.suffix(kept).joined(separator: ".")
    }

    /** The subdomains from whole to none, the start going first, for the widest that fits beside the domain. */
    var shortened: [String] {
        guard !subdomains.isEmpty else { return [""] }
        let labels = subdomains.dropLast().split(separator: ".", omittingEmptySubsequences: false)
        // A long tail of labels: only the last few can fit anyway.
        return [subdomains] + (1..<max(1, labels.count)).map { "…" + labels.dropFirst($0).joined(separator: ".") + "." }.suffix(6) + ["…"]
    }

    /**
     * The host of [url] as the system reads it, so what is shown is what opens: without the user name before @, the
     * port and a leading www. Foreign letters stay in their xn-- form, where a look-alike can't pass for the real
     * name; only a wholly Cyrillic address (приклад.укр) is spelled out. Nil when the address can't be opened.
     */
    static func shown(_ url: String) -> String? {
        guard let parsed = URL(string: url), var host = encodedHost(parsed.absoluteString) else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return nil }
        if host.hasPrefix("www."), host.dropFirst(4).contains(".") { host.removeFirst(4) }
        let written = authorityHost(url)
        if written.unicodeScalars.allSatisfy({ (0x0400...0x045F).contains($0.value) || $0.value == 0x0491 || "0123456789-.".unicodeScalars.contains($0) }),
           written.last?.isLetter == true, URL(string: "https://" + written).flatMap({ encodedHost($0.absoluteString) }) == host {
            return written
        }
        return host
    }

    private static func encodedHost(_ url: String) -> String? {
        guard let host = URLComponents(string: url)?.encodedHost, !host.isEmpty else { return nil }
        return (host.removingPercentEncoding ?? host).lowercased()
    }

    /** The host as the code spells it. */
    private static func authorityHost(_ url: String) -> String {
        guard let start = url.range(of: "://")?.upperBound else { return "" }
        var host = url[start...].prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        return host.prefix { $0 != ":" }.lowercased()
    }

    /** Country domains sell names one level lower under these ("bbc.co.uk", "shop.com.ua"). */
    private static let sharedSecondLevels: Set<String> = [
        "ac", "co", "com", "edu", "gob", "gov", "gouv", "in", "info", "ltd", "mil", "ne", "net", "nom", "or", "org", "sch",
        // Ukraine's regions
        "ck", "cn", "cv", "dn", "dp", "if", "kh", "kharkov", "kharkiv", "kherson", "khmelnitskiy", "kiev", "kr", "ks", "kyiv", "lg",
        "lviv", "mk", "od", "odesa", "odessa", "pl", "poltava", "rv", "sumy", "te", "uz", "vn", "zp", "zt",
    ]
}

/**
 * Which code the viewfinder shows, from one sighting after another: a code stays up for holdSeconds after its last
 * sighting, so a missed frame doesn't make it blink, and a dismissed code stays away until it has been out of view
 * for holdSeconds. Port of Android's QrTracker.
 */
struct QrTracker {
    var holdSeconds: TimeInterval = 1.5
    /** The code shown, or nil. */
    private(set) var shown: QrPayload?
    private var lastSeen: TimeInterval = 0
    private var dismissed: String?
    private var dismissedSeen: TimeInterval = 0

    /** A sighting at now: text, or nil for no code. Returns whether shown changed. */
    mutating func update(_ text: String?, now: TimeInterval) -> Bool {
        let before = shown
        let code = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let seen = code?.isEmpty == false ? code : nil
        if let seen, seen == dismissed { dismissedSeen = now }
        if dismissed != nil && now - dismissedSeen > holdSeconds { dismissed = nil }
        if let seen, seen != dismissed {
            if shown?.text != seen { shown = QrPayload.parse(seen) }
            lastSeen = now
        } else if shown != nil && now - lastSeen > holdSeconds {
            shown = nil
        }
        return shown != before
    }

    /** The bar's ✕: hides the code shown until it leaves the view. */
    mutating func dismiss(now: TimeInterval) {
        guard let s = shown else { return }
        dismissed = s.text
        dismissedSeen = now
        shown = nil
    }

    mutating func clear() {
        shown = nil
        dismissed = nil
    }
}
