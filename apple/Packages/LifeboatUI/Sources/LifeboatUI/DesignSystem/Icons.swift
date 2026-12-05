import AppKit
import LifeboatCore
import SwiftUI

/// The stored icon of a Space or item: one emoji, a `symbol:<name>` from the shared vocabulary, or nothing.
public enum StoredIcon: Equatable, Sendable {
    case none
    case emoji(String)
    /// An SF Symbol name, already mapped from the vocabulary.
    case symbol(String)

    public init(_ stored: String?) {
        guard let stored = stored?.trimmingCharacters(in: .whitespaces), !stored.isEmpty else {
            self = .none
            return
        }
        if stored.hasPrefix("symbol:") {
            self = .symbol(SymbolVocabulary.systemName(for: String(stored.dropFirst("symbol:".count))))
        } else {
            self = .emoji(stored)
        }
    }
}

/// The icon names the data file may hold (Arc's own vocabulary, see shared/fixtures/arc/FORMAT.md)
/// and the SF Symbol each one is drawn with. A name that is not known is drawn with a neutral
/// glyph and kept as it is in the data.
public enum SymbolVocabulary {
    public static let neutral = "circle.grid.2x2.fill"

    public static let table: [String: String] = [
        "star": "star.fill", "bookmark": "bookmark.fill", "heart": "heart.fill", "flag": "flag.fill",
        "flash": "bolt.fill", "triangle": "triangle.fill", "medical": "cross.case.fill",
        "notifications": "bell.fill", "bulb": "lightbulb.fill", "shapes": "square.on.circle.fill",
        "grid": "square.grid.2x2.fill", "apps": "square.grid.3x3.fill", "layers": "square.3.layers.3d",
        "server": "server.rack", "albums": "rectangle.stack.fill", "copy": "doc.on.doc.fill",
        "folder": "folder.fill", "fileTrayFull": "tray.full.fill", "calendar": "calendar",
        "mail": "envelope.fill", "checkbox": "checkmark.square.fill", "document": "doc.text.fill",
        "book": "book.fill", "chatBubbleEllipses": "ellipsis.bubble.fill", "people": "person.2.fill",
        "terminal": "terminal.fill", "construction": "hammer.fill", "square": "square.fill",
        "egg": "oval.fill", "ellipse": "circle.fill", "moon": "moon.fill", "sunny": "sun.max.fill",
        "planet": "globe", "leaf": "leaf.fill", "cloud": "cloud.fill", "paw": "pawprint.fill",
        "bag": "bag.fill", "gift": "gift.fill", "bed": "bed.double.fill", "restaurant": "fork.knife",
        "barbell": "dumbbell.fill", "airplane": "airplane", "musicalNote": "music.note",
        "colorPallete": "paintpalette.fill", "video": "video.fill", "bandage": "bandage.fill",
        "code": "chevron.left.forwardslash.chevron.right", "baseball": "baseball.fill",
        "cloudOutline": "cloud", "map": "map.fill", "bonfire": "flame.fill", "pizza": "fork.knife.circle.fill",
        "skull": "exclamationmark.triangle.fill", "receipt": "doc.plaintext.fill",
        "thumbsUp": "hand.thumbsup.fill", "train": "tram.fill", "briefcase": "briefcase.fill",
        "envelope": "envelope.fill", "file": "doc.fill", "cursor": "cursorarrow",
        "disk": "externaldrive.fill", "stop": "stop.fill", "tools": "wrench.and.screwdriver.fill",
        "pencil": "pencil", "message": "message.fill", "users": "person.3.fill",
        "github": "chevron.left.forwardslash.chevron.right", "anchored": "sailboat.fill",
        "circle": "circle.fill", "house": "house.fill",
    ]

    /// The names the Space editor offers, in the order it shows them.
    public static let offered: [String] = [
        "briefcase", "house", "star", "heart", "book", "code", "terminal", "people", "mail", "calendar",
        "bulb", "leaf", "moon", "sunny", "planet", "airplane", "musicalNote", "video", "bag", "gift",
        "restaurant", "barbell", "paw", "flash", "flag", "map", "pencil", "tools", "folder", "bookmark",
    ]

    public static func systemName(for name: String) -> String {
        if let mapped = table[name] { return mapped }
        // A file written by a later version, or by hand, may already hold an SF Symbol name.
        if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { return name }
        return neutral
    }

    /// A word VoiceOver can say for an icon name.
    public static func spokenName(for name: String) -> String {
        var words = ""
        for character in name {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(contentsOf: character.lowercased())
        }
        return words
    }
}

/// A Space's mark: its icon on a disc of its colour.
public struct SpaceMark: View {
    public var icon: String?
    public var colorHex: String
    public var name: String
    public var side: CGFloat
    /// Draws the disc filled with the colour (the active Space) or as a quiet tint (the others).
    public var isProminent: Bool

    @Environment(\.lbTheme) private var theme

    public init(icon: String?, colorHex: String, name: String, side: CGFloat = 22, isProminent: Bool = true) {
        self.icon = icon
        self.colorHex = colorHex
        self.name = name
        self.side = side
        self.isProminent = isProminent
    }

    public var body: some View {
        let color = RGB(hex: colorHex) ?? LifeboatTheme.neutralSpaceColor
        let fill = isProminent ? color.readable(on: .white, ratio: 2.6) : theme.base.mixed(with: color, theme.isDark ? 0.3 : 0.2)
        let ink = isProminent ? RGB.white : color.readable(on: fill, ratio: 4.5)
        ZStack {
            Circle().fill(fill.color)
            switch StoredIcon(icon) {
            case .emoji(let emoji):
                Text(emoji).font(.system(size: side * 0.56))
            case .symbol(let symbol):
                Image(systemName: symbol)
                    .font(.system(size: side * 0.48, weight: .semibold))
                    .foregroundStyle(ink.color)
            case .none:
                Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                    .font(.system(size: side * 0.5, weight: .bold, design: .rounded))
                    .foregroundStyle(ink.color)
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

/// The icon of a page: a letter tile in the Space's colour, the item's own emoji or symbol, or
/// (only when the user has turned site icons on) the site's icon.
public struct SiteIcon: View {
    public var title: String
    public var url: String
    public var icon: String?
    public var side: CGFloat
    /// A closed pinned item is drawn quieter than an open one.
    public var isDimmed: Bool

    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type
    @Environment(FaviconStore.self) private var favicons: FaviconStore?

    public init(title: String, url: String, icon: String? = nil, side: CGFloat = 18, isDimmed: Bool = false) {
        self.title = title
        self.url = url
        self.icon = icon
        self.side = side
        self.isDimmed = isDimmed
    }

    public var body: some View {
        Group {
            switch StoredIcon(icon) {
            case .emoji(let emoji):
                Text(emoji).font(.system(size: side * 0.82)).frame(width: side, height: side)
            case .symbol(let symbol):
                tile { Image(systemName: symbol).font(.system(size: side * 0.52, weight: .semibold)) }
            case .none:
                if let image = favicons?.image(for: url) {
                    Image(nsImage: image).resizable().interpolation(.high)
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: side * 0.22, style: .continuous))
                } else {
                    tile { Text(SiteIcon.letter(title: title, url: url)).font(type.tileLetter(side: side)) }
                }
            }
        }
        .opacity(isDimmed ? 0.55 : 1)
        .accessibilityHidden(true)
    }

    private func tile<Glyph: View>(@ViewBuilder _ glyph: () -> Glyph) -> some View {
        glyph()
            .foregroundStyle(theme.tileInk.color)
            .frame(width: side, height: side)
            .background(RoundedRectangle(cornerRadius: side * 0.3, style: .continuous).fill(theme.tileFill.color))
    }

    /// The letter a tile shows: the first letter of the site's name ("G" for mail.google.com, "B"
    /// for www.bbc.co.uk), or of the title when the address has no host.
    public nonisolated static func letter(title: String, url: String) -> String {
        if let host = URLComponents(string: url)?.host?.lowercased(), let name = siteName(ofHost: host),
           let first = name.first(where: { $0.isLetter || $0.isNumber }) {
            return String(first).uppercased()
        }
        if let first = title.first(where: { $0.isLetter || $0.isNumber }) { return String(first).uppercased() }
        return "•"
    }

    /// The part of a host that names the site: the label before the ending ("google" in
    /// mail.google.com, "bbc" in www.bbc.co.uk, "localhost" in localhost). A numeric address is
    /// its own name.
    nonisolated static func siteName(ofHost host: String) -> String? {
        let labels = host.split(separator: ".").map(String.init)
        guard !labels.isEmpty else { return nil }
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) || host.contains(":") { return host }
        guard labels.count >= 2 else { return labels[0] }
        var index = labels.count - 2
        // Endings in two parts: co.uk, com.au, co.jp.
        if labels.count >= 3, labels[labels.count - 1].count == 2, labels[index].count <= 3 { index -= 1 }
        return labels[index]
    }
}

/// Site icons, fetched only while the user has turned them on (they are off by default, because
/// the only network call Lifeboat makes by itself is its update check).
///
/// A fetch asks the site itself for `/favicon.ico` on a session with no cookies and no cache,
/// gives up after five seconds and refuses anything over 256 kB. Nothing is sent but the request.
@MainActor
@Observable
public final class FaviconStore {
    /// The device preference that turns site icons on.
    public static let preferenceKey = "showSiteIcons"

    public private(set) var isEnabled: Bool
    private var images: [String: NSImage] = [:]
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private let fetch: @Sendable (URL) async -> Data?

    /// - Parameter fetch: how an icon's bytes are fetched; tests replace it.
    public init(isEnabled: Bool = false, fetch: (@Sendable (URL) async -> Data?)? = nil) {
        self.isEnabled = isEnabled
        self.fetch = fetch ?? FaviconStore.fetchFromSite
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled {
            images.removeAll()
            attempted.removeAll()
        }
    }

    /// The icon for a page's site if it has been fetched. Asking starts the fetch when icons are on.
    public func image(for address: String) -> NSImage? {
        guard isEnabled, let host = FaviconStore.host(of: address) else { return nil }
        if let image = images[host] { return image }
        if attempted.insert(host).inserted, let url = URL(string: "https://\(host)/favicon.ico") {
            Task { [fetch] in
                guard let data = await fetch(url), let image = NSImage(data: data), image.isValid else { return }
                self.store(image, for: host)
            }
        }
        return nil
    }

    private func store(_ image: NSImage, for host: String) {
        guard isEnabled else { return }
        images[host] = image
    }

    static func host(of address: String) -> String? {
        guard let components = URLComponents(string: address), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = components.host?.lowercased(), !host.isEmpty,
              host != "localhost" else { return nil }
        return host
    }

    private static let fetchFromSite: @Sendable (URL) async -> Data? = { url in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 256 * 1024 else { return nil }
        return data
    }
}
