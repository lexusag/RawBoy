import Foundation

/** The language setting: follow the phone, or force one of the supported languages. Mirrors Android's `AppLanguage`. */
enum AppLanguage: String, CaseIterable {
    case system, english, ukrainian

    /** The ISO code, nil for `system`. */
    var code: String? {
        switch self {
        case .system: nil
        case .english: "en"
        case .ukrainian: "uk"
        }
    }

    /** Each language in its own name, so it can be found whatever the screen says now. */
    var label: String {
        switch self {
        case .system: "Phone"
        case .english: "English"
        case .ukrainian: "Українська"
        }
    }

    static func of(_ raw: String?) -> AppLanguage { raw.flatMap(AppLanguage.init(rawValue:)) ?? .system }
}

/**
 * Translations for the camera's own text, as Android's `Strings` (same keys, same table). The code keeps its English
 * text as the key: `tr("Settings")` returns it as written unless the language in force has a translation, so a string
 * nobody translated yet shows in English. Placeholders are `%s`, filled in order by the `args` of `tr`.
 *
 * The preference is read when a view's body runs; the setting that holds it is published by the view model, so
 * changing the language redraws the screen.
 */
enum Strings {
    private static let lock = NSLock()
    private static var chosen: AppLanguage = .system

    /** Languages with a translation table; English is the keys themselves. */
    private static let tables: [String: [String: String]] = ["uk": ukrainian]

    static var preference: AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return chosen
    }

    static func choose(_ language: AppLanguage) {
        lock.lock()
        chosen = language
        lock.unlock()
    }

    /** The language code in force: the choice, else the phone's language when we have it, else English. */
    static func effective(phone: String? = nil) -> String {
        let code = preference.code ?? phone ?? Locale.preferredLanguages.first.map { String($0.prefix { $0 != "-" && $0 != "_" }) } ?? "en"
        return tables[code] != nil ? code : "en"
    }

    static func translate(_ text: String, _ args: [Any?] = []) -> String {
        let pattern = tables[effective()]?[text] ?? text
        return args.isEmpty ? pattern : formatPattern(pattern, args)
    }

    /** `%s` placeholders in order; `%%` stays a percent sign. Not String(format:): a stray `%` mustn't misread. */
    static func formatPattern(_ pattern: String, _ args: [Any?]) -> String {
        var out = ""
        var next = 0
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "%", i + 1 < chars.count {
                let n = chars[i + 1]
                if n == "s", next < args.count {
                    out += args[next].map { "\($0)" } ?? "nil"
                    next += 1
                    i += 2
                    continue
                }
                if n == "%" {
                    out.append("%")
                    i += 2
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }
}

/** Translate [text] into the language in force. */
func tr(_ text: String, _ args: Any?...) -> String { Strings.translate(text, args) }

/** The light of a photo: "Light" in the table is a weight ("Легка"). */
func trLightTab() -> String { Strings.effective() == "uk" ? "Світло" : "Light" }

/** A choice list's "On" / "Off": the table's are short ones for switches' values ("Увімк."). */
func trSwitched(_ on: Bool) -> String {
    Strings.effective() == "uk" ? (on ? "Увімкнено" : "Вимкнено") : (on ? "On" : "Off")
}

/** Plural-aware frame count label (English: "1 frame" / "4 frames"; Ukrainian: "1 кадр" / "4 кадри" / "8 кадрів"). */
func trFrames(_ count: Int) -> String {
    if Strings.effective() == "uk" {
        let mod100 = abs(count) % 100
        let mod10 = abs(count) % 10
        if mod10 == 1 && mod100 != 11 { return "\(count) кадр" }
        if (2...4).contains(mod10) && !(12...14).contains(mod100) { return "\(count) кадри" }
        return "\(count) кадрів"
    }
    return count == 1 ? "1 frame" : "\(count) frames"
}

/** The editor's card after a paste, with the right plural. */
func trPastedLayers(_ n: Int) -> String {
    guard Strings.effective() == "uk" else { return n == 1 ? "Pasted with 1 local edit" : "Pasted with \(n) local edits" }
    let few = (2...4).contains(n % 10) && !(12...14).contains(n % 100)
    return "Вставлено, " + (n % 10 == 1 && n % 100 != 11 ? "\(n) локальна правка" : few ? "\(n) локальні правки" : "\(n) локальних правок")
}

func trPasteParts(_ n: Int) -> String {
    guard Strings.effective() == "uk" else { return n == 1 ? "Paste 1 part" : "Paste \(n) parts" }
    let few = (2...4).contains(n % 10) && !(12...14).contains(n % 100)
    return "Вставити " + (n % 10 == 1 && n % 100 != 11 ? "\(n) частину" : few ? "\(n) частини" : "\(n) частин")
}

/** The middle of Levels: "Mid" in the table is an amount ("Середньо"). */
func trMidLevel() -> String { Strings.effective() == "uk" ? "Середина" : "Mid" }
