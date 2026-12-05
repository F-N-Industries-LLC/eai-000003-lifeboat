import Foundation

// What every importer shares (build document X1 and X2): the size limit, the white space that is
// trimmed, which addresses are taken, and how a user name and password are removed from one. Each
// rule is textual, so that the Mac app, the extension and the Windows app give the same string.

public enum ImportLimits {
    /// A file longer than this is refused before it is parsed: 64 MB.
    public static let maximumFileBytes = 67_108_864
    /// Arc folders are followed down to this level, counting a section's own items as level 1.
    public static let arcWalkLevels = 64
}

public enum ImportText {
    /// Removes spaces, tabs, carriage returns and line feeds from both ends, and nothing else.
    public static func trimmed(_ text: String?) -> String {
        guard let text else { return "" }
        let scalars = text.unicodeScalars
        func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" || scalar == "\r" || scalar == "\n" }
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
              let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[first...last])
    }

    /// True for an address that begins with `http://` or `https://`, compared without regard to case.
    public static func isImportable(_ address: String) -> Bool {
        let bytes = address.utf8.prefix(8).map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }
        return bytes.starts(with: Array("http://".utf8)) || bytes.starts(with: Array("https://".utf8))
    }

    /// Removes a user name and password from an address and changes nothing else: from the end of
    /// `://`, up to and including the last `@` that comes before the first `/`, `?` or `#`.
    /// `https://sam:hunter2@intranet.example.com/wiki` becomes `https://intranet.example.com/wiki`.
    public static func removingCredentials(_ address: String) -> String {
        let bytes = Array(address.utf8)
        guard bytes.count >= 3 else { return address }
        var start: Int?
        for index in 0...(bytes.count - 3) where bytes[index] == 0x3A && bytes[index + 1] == 0x2F && bytes[index + 2] == 0x2F {
            start = index + 3
            break
        }
        guard let start else { return address }
        var end = bytes.count
        for index in start..<bytes.count where bytes[index] == 0x2F || bytes[index] == 0x3F || bytes[index] == 0x23 {
            end = index
            break
        }
        guard start < end, let at = bytes[start..<end].lastIndex(of: 0x40) else { return address }
        return String(decoding: bytes[..<start] + bytes[(at + 1)...], as: UTF8.self)
    }

    /// An emoji with every U+FE0F (VARIATION SELECTOR-16) removed. Arc writes some emoji with it
    /// and some without; they are the same emoji, so icons are compared in this form and stored as written.
    public static func comparableIcon(_ icon: String?) -> String? {
        guard let icon else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in icon.unicodeScalars where scalar.value != 0xFE0F { scalars.append(scalar) }
        return String(scalars)
    }

    /// The length of a file in bytes, read from the file system without opening the file.
    static func length(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
