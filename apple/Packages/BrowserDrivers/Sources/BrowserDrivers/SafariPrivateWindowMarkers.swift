import Foundation

/// How a Safari Private Browsing window is recognised.
///
/// Safari's scripting dictionary (`Safari.sdef`, read from Safari 27.0.1) has no property that says a
/// window is private: a window offers `name`, `id`, `index`, `bounds`, `miniaturized`, `visible`,
/// `current tab` and its tabs, and a tab offers `URL`, `name`, `index` and `visible`. Nothing else.
///
/// What Safari does have is a localised string named "Private Browsing (window title)" among its own
/// resources, used as a title for private windows. So a window is treated as private, and dropped,
/// when its name is that marker or carries it in front of the page title ("Private Browsing — Apple"),
/// in any of Safari's localisations. The table below was generated from the Safari installed when
/// this was written; `installed(safariAt:)` adds whatever the Safari actually on the Mac says, so a
/// reworded marker in a later Safari is picked up without a new build.
///
/// This is a heuristic, and it errs towards hiding: an ordinary window whose page title happens to
/// begin with the marker is hidden too. It has NOT been confirmed against a live private window.
public struct SafariPrivateWindowMarkers: Equatable, Sendable {
    /// The strings of one of Safari's localisations.
    public struct Localisation: Equatable, Hashable, Sendable {
        /// "Private Browsing (window title)".
        public var title: String
        /// "Local tab groups display title": how Safari joins a label and a page title ("%@ — %@").
        public var titleFormat: String
        /// "%@, Private Browsing": the same said after a page title.
        public var spokenFormat: String
        /// "Private Browsing Is Locked".
        public var locked: String

        public init(title: String, titleFormat: String = "", spokenFormat: String = "", locked: String = "") {
            self.title = title
            self.titleFormat = titleFormat
            self.spokenFormat = spokenFormat
            self.locked = locked
        }
    }

    /// A name is private when it starts with `prefix` and ends with `suffix`. One of the two may be empty.
    public struct Pattern: Equatable, Hashable, Sendable {
        public var prefix: String
        public var suffix: String
    }

    /// Bare markers: a name is private when it is one of these, or starts with one followed by
    /// anything that is not a letter or digit.
    public let titles: [String]
    /// Names that are private as they stand (the markers, and the "locked" titles).
    public let exactNames: [String]
    /// Marker joined to a page title, in the ways Safari's own formats join them.
    public let patterns: [Pattern]

    public init(localisations: [Localisation]) {
        var titles = Set<String>()
        var exact = Set<String>()
        var patterns = Set<Pattern>()
        for localisation in localisations {
            let title = Self.clean(localisation.title)
            guard !title.isEmpty else { continue }
            titles.insert(title)
            exact.insert(title)
            let locked = Self.clean(localisation.locked)
            if !locked.isEmpty { exact.insert(locked) }

            // The marker in front of a page title: by Safari's own format, and by the usual separators.
            if let joined = Self.fill(format: localisation.titleFormat, firstWith: title) {
                patterns.insert(joined)
            }
            for separator in [" \u{2014} ", " \u{2013} ", " - ", ": ", "\u{A0}\u{2014} ", "\u{A0}\u{2013} "] {
                patterns.insert(Pattern(prefix: title + separator, suffix: ""))
            }
            // The marker said after (or before) a page title.
            if let spoken = Self.split(format: localisation.spokenFormat) {
                patterns.insert(spoken)
            }
        }
        self.titles = titles.sorted()
        self.exactNames = exact.sorted()
        self.patterns = patterns.sorted { ($0.prefix, $0.suffix) < ($1.prefix, $1.suffix) }
    }

    /// True when a window with this name must not be listed.
    public func matches(_ windowName: String) -> Bool {
        let name = Self.clean(windowName).lowercased()
        guard !name.isEmpty else { return false }
        for title in titles {
            let marker = title.lowercased()
            guard name.hasPrefix(marker) else { continue }
            let rest = name.dropFirst(marker.count)
            guard let next = rest.first else { return true }
            if !next.isLetter && !next.isNumber { return true }
        }
        if exactNames.contains(where: { $0.lowercased() == name }) { return true }
        for pattern in patterns {
            let prefix = pattern.prefix.lowercased()
            let suffix = pattern.suffix.lowercased()
            if name.count >= prefix.count + suffix.count, name.hasPrefix(prefix), name.hasSuffix(suffix) { return true }
        }
        return false
    }

    /// Texts of which every name that `exactNames` or `patterns` can match contains at least one,
    /// letter for letter. The snapshot script splits a window's name at these in one operation:
    /// a name that does not split matches nothing, and none of the patterns has to be tried.
    /// (Trying them all took about 9 ms of processor time for every window, every look.)
    var needles: [String] {
        var needles = titles
        func covered(_ texts: [String]) -> Bool {
            texts.contains { text in needles.contains { text.contains($0) } }
        }
        for name in exactNames where !covered([name]) { needles.append(name) }
        for pattern in patterns {
            let parts = [pattern.prefix, pattern.suffix].filter { !$0.isEmpty }
            guard !parts.isEmpty, !covered(parts) else { continue }
            needles.append(parts.max { $0.count < $1.count } ?? parts[0])
        }
        return needles
    }

    public func union(_ other: SafariPrivateWindowMarkers) -> SafariPrivateWindowMarkers {
        SafariPrivateWindowMarkers(
            titles: Set(titles).union(other.titles), exactNames: Set(exactNames).union(other.exactNames),
            patterns: Set(patterns).union(other.patterns))
    }

    private init(titles: Set<String>, exactNames: Set<String>, patterns: Set<Pattern>) {
        self.titles = titles.sorted()
        self.exactNames = exactNames.sorted()
        self.patterns = patterns.sorted { ($0.prefix, $0.suffix) < ($1.prefix, $1.suffix) }
    }

    // MARK: Reading Safari's own strings

    /// The built-in table plus the markers of the Safari at `applicationURL` (and of the system's
    /// Safari framework). Reads a few small values out of Safari's localisation files; never writes.
    public static func installed(safariAt applicationURL: URL?) -> SafariPrivateWindowMarkers {
        var folders: [URL] = []
        if let applicationURL {
            folders.append(applicationURL.appendingPathComponent("Contents/Frameworks/Safari.framework/Resources"))
            folders.append(applicationURL.appendingPathComponent("Contents/Frameworks/Safari.framework/Versions/A/Resources"))
            folders.append(applicationURL.appendingPathComponent("Contents/Resources"))
        }
        folders.append(URL(fileURLWithPath: "/System/Library/PrivateFrameworks/Safari.framework/Resources"))
        return builtIn.union(SafariPrivateWindowMarkers(localisations: folders.flatMap(localisations(inResources:))))
    }

    /// The marker strings of every localisation under one Resources folder.
    public static func localisations(inResources folder: URL) -> [Localisation] {
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        var found: [Localisation] = []
        for child in children where child.pathExtension == "lproj" {
            let file = child.appendingPathComponent("Localizable.strings")
            guard let strings = NSDictionary(contentsOf: file) as? [String: Any],
                  let title = strings["Private Browsing (window title)"] as? String else { continue }
            found.append(Localisation(
                title: title,
                titleFormat: strings["Local tab groups display title"] as? String ?? "",
                spokenFormat: strings["%@, Private Browsing"] as? String ?? "",
                locked: strings["Private Browsing Is Locked"] as? String ?? ""))
        }
        return found
    }

    // MARK: Formats

    /// Removes the invisible direction marks some localisations put around a placeholder.
    static func strip(_ text: String) -> String {
        let invisible: Set<Unicode.Scalar> = ["\u{200E}", "\u{200F}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{FEFF}"]
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !invisible.contains(scalar) { scalars.append(scalar) }
        return String(scalars)
    }

    static func clean(_ text: String) -> String {
        strip(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmingLeadingSpace(_ text: String) -> String {
        String(text.drop(while: \.isWhitespace))
    }

    private static func trimmingTrailingSpace(_ text: String) -> String {
        var text = text
        while let last = text.last, last.isWhitespace { text.removeLast() }
        return text
    }

    /// The pieces of a format string around its `%@` placeholders ("%@ — %@", "%1$@ — %2$@", "%[tt]@").
    static func pieces(of format: String) -> (texts: [String], order: [Int])? {
        guard let expression = try? NSRegularExpression(pattern: "%(?:(\\d+)\\$)?(?:\\[[^\\]]*\\])?@") else { return nil }
        let whole = NSRange(format.startIndex..., in: format)
        let matches = expression.matches(in: format, range: whole)
        guard !matches.isEmpty else { return nil }
        var texts: [String] = []
        var order: [Int] = []
        var cursor = format.startIndex
        for (position, match) in matches.enumerated() {
            guard let range = Range(match.range, in: format) else { return nil }
            texts.append(String(format[cursor..<range.lowerBound]))
            if let numbered = Range(match.range(at: 1), in: format), let number = Int(format[numbered]) {
                order.append(number)
            } else {
                order.append(position + 1)
            }
            cursor = range.upperBound
        }
        texts.append(String(format[cursor...]))
        return (texts, order)
    }

    /// A two-placeholder format with its first argument filled in: "%@ — %@" and "Private Browsing"
    /// give the prefix "Private Browsing — ".
    static func fill(format: String, firstWith title: String) -> Pattern? {
        guard let (texts, order) = pieces(of: format), order.count == 2, texts.count == 3 else { return nil }
        let parts = texts.map(strip)
        if order == [1, 2] {
            return Pattern(prefix: trimmingLeadingSpace(parts[0]) + title + parts[1], suffix: trimmingTrailingSpace(parts[2]))
        }
        if order == [2, 1] {
            // The page title comes first in this language.
            return Pattern(prefix: trimmingLeadingSpace(parts[0]), suffix: parts[1] + title + trimmingTrailingSpace(parts[2]))
        }
        return nil
    }

    /// A one-placeholder format as what stands before and after the placeholder:
    /// "%@, Private Browsing" gives the suffix ", Private Browsing".
    static func split(format: String) -> Pattern? {
        guard let (texts, order) = pieces(of: format), order.count == 1, texts.count == 2 else { return nil }
        let prefix = trimmingLeadingSpace(strip(texts[0]))
        let suffix = trimmingTrailingSpace(strip(texts[1]))
        // Only whitespace or direction marks around the placeholder: no marker text at all.
        guard !clean(prefix).isEmpty || !clean(suffix).isEmpty else { return nil }
        return Pattern(prefix: clean(prefix).isEmpty ? "" : prefix, suffix: clean(suffix).isEmpty ? "" : suffix)
    }

    // MARK: Built in

    public static let builtIn = SafariPrivateWindowMarkers(localisations: builtInLocalisations)

    public static let builtInLocalisations: [Localisation] = [
        // Generated from Safari 27.0.1's Localizable.strings (44 localisations, 38 distinct rows).
        Localisation(title: "تصفح خاص", titleFormat: "%@ — %@", spokenFormat: "\u{200F}%@، التصفح الخاص", locked: "التصفح الخاص مقفل"), // ar
        Localisation(title: "Navegació privada", titleFormat: "%@: %@", spokenFormat: "%@, navegació privada", locked: "Navegació privada bloquejada"), // ca
        Localisation(title: "Anonymní procházení", titleFormat: "%@ – %@", spokenFormat: "%@, anonymní procházení", locked: "Anonymní prohlížení je zamknuté"), // cs
        Localisation(title: "Privat browser", titleFormat: "%@ – %@", spokenFormat: "%@, privat browser", locked: "Privat browser er låst"), // da
        Localisation(title: "Privates Surfen", titleFormat: "%@ – %@", spokenFormat: "%@, „Privates Surfen“", locked: "„Privates Surfen“ ist gesperrt"), // de
        Localisation(title: "Ιδιωτική περιήγηση", titleFormat: "%@ – %@", spokenFormat: "%@, Ιδιωτική περιήγηση", locked: "Η Ιδιωτική περιήγηση είναι κλειδωμένη"), // el
        Localisation(title: "Private Browsing", titleFormat: "%@ — %@", spokenFormat: "%@, Private Browsing", locked: "Private Browsing Is Locked"), // en
        Localisation(title: "Navegación privada", titleFormat: "%@ — %@", spokenFormat: "%@, navegación privada", locked: "La navegación privada está bloqueada"), // es
        Localisation(title: "Navegación privada", titleFormat: "%@ — %@", spokenFormat: "%@ con navegación privada", locked: "Navegación privada bloqueada"), // es_419
        Localisation(title: "Yksityinen selaus", titleFormat: "%@ – %@", spokenFormat: "%@, yksityinen selaus", locked: "Yksityinen selaus on lukittu"), // fi
        Localisation(title: "Navigation privée", titleFormat: "%@ — %@", spokenFormat: "%@, navigation privée", locked: "La navigation privée est verrouillée"), // fr
        Localisation(title: "Navigation privée", titleFormat: "%@\u{A0}– %@", spokenFormat: "%@, navigation privée", locked: "Navigation privée verrouillée"), // fr_CA
        Localisation(title: "גלישה פרטית", titleFormat: "%@ — %@", spokenFormat: "\u{200F}%@, בגלישה פרטית", locked: "מצב ״גלישה פרטית״ נעול"), // he
        Localisation(title: "गोपनीय ब्राउज़िंग", titleFormat: "%1$@ — %2$@", spokenFormat: "%@, गोपनीय ब्राउज़िंग", locked: "गोपनीय ब्राउज़िंग लॉक है"), // hi
        Localisation(title: "Privatno pretraživanje", titleFormat: "%@ — %@", spokenFormat: "%@, privatno pretraživanje", locked: "Privatno je pretraživanje zaključano"), // hr
        Localisation(title: "Privát böngészés", titleFormat: "%@ – %@", spokenFormat: "%@, privát böngészés", locked: "A Privát böngészés zárolva van"), // hu
        Localisation(title: "Penelusuran Pribadi", titleFormat: "%@ — %@", spokenFormat: "%@, Penelusuran Pribadi", locked: "Penelusuran Pribadi Dikunci"), // id
        Localisation(title: "Navigazione privata", titleFormat: "%@ - %@", spokenFormat: "%@, navigazione privata", locked: "La navigazione privata è bloccata"), // it
        Localisation(title: "プライベートブラウズ", titleFormat: "%@ — %@", spokenFormat: "%@、プライベートブラウズ", locked: "プライベートブラウズはロックされています"), // ja
        Localisation(title: "개인정보 보호 브라우징", titleFormat: "%@ — %@", spokenFormat: "%@, 개인정보 보호 브라우징", locked: "개인정보 보호 브라우징이 잠겨 있음"), // ko
        Localisation(title: "Pelayaran Peribadi", titleFormat: "%@ — %@", spokenFormat: "%@, Pelayaran Peribadi", locked: "Pelayaran Peribadi Dikunci"), // ms
        Localisation(title: "Privémodus", titleFormat: "%@ — %@", spokenFormat: "%@, privémodus", locked: "De privémodus is vergrendeld"), // nl
        Localisation(title: "Privat nettlesing", titleFormat: "%@ – %@", spokenFormat: "%@, Privat nettlesing", locked: "Privat nettlesing er låst"), // no
        Localisation(title: "Przeglądanie prywatne", titleFormat: "%@ — %@", spokenFormat: "%@, przeglądanie prywatne", locked: "Przeglądanie prywatne jest zablokowane"), // pl
        Localisation(title: "Navegação Privada", titleFormat: "%@ — %@", spokenFormat: "%@, Navegação Privada", locked: "A Navegação Privada Está Bloqueada"), // pt
        Localisation(title: "Navegação privada", titleFormat: "%@ – %@", spokenFormat: "%@, navegação privada", locked: "Navegação privada bloqueada"), // pt_PT
        Localisation(title: "Navigare privată", titleFormat: "%@ – %@", spokenFormat: "%@, navigare privată", locked: "Navigarea privată este blocată"), // ro
        Localisation(title: "Частный доступ", titleFormat: "%@\u{A0}— %@", spokenFormat: "%@, частный доступ", locked: "Частный доступ заблокирован"), // ru
        Localisation(title: "Anonymné prezeranie", titleFormat: "%@ – %@", spokenFormat: "%@, anonymné prezeranie", locked: "Anonymné prezeranie je zamknuté"), // sk
        Localisation(title: "Zasebno brskanje", titleFormat: "%@ – %@", spokenFormat: "%@, zasebno brskanje", locked: "Zasebno brskanje je zaklenjeno"), // sl
        Localisation(title: "Privat surfning", titleFormat: "%@ – %@", spokenFormat: "%@, privat surfning", locked: "Privat surfning är låst"), // sv
        Localisation(title: "ท่องเว็บแบบส่วนตัว", titleFormat: "%@ — %@", spokenFormat: "ท่องเว็บแบบส่วนตัวเรื่อง%[tt]@", locked: "การท่องเว็บแบบส่วนตัวถูกล็อคอยู่"), // th
        Localisation(title: "Özel Dolaşma", titleFormat: "%@ — %@", spokenFormat: "%@, Özel Dolaşma", locked: "Özel Dolaşma Kilitli"), // tr
        Localisation(title: "Приватний перегляд", titleFormat: "%@\u{A0}— %@", spokenFormat: "%@, приватний перегляд", locked: "Приватний перегляд замкнено"), // uk
        Localisation(title: "Duyệt riêng tư", titleFormat: "%@ — %@", spokenFormat: "%@, Duyệt riêng tư", locked: "Duyệt riêng tư được khóa"), // vi
        Localisation(title: "无痕浏览", titleFormat: "%@ — %@", spokenFormat: "%@，无痕浏览", locked: "无痕浏览已锁定"), // zh_CN
        Localisation(title: "私密瀏覽", titleFormat: "%@ — %@", spokenFormat: "%@，「私密瀏覽」", locked: "私密瀏覽已鎖定"), // zh_HK
        Localisation(title: "私密瀏覽", titleFormat: "%@ — %@", spokenFormat: "%@，私密瀏覽", locked: "私密瀏覽已鎖定"), // zh_TW
    ]
}
