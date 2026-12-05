import AppKit
import BrowserDrivers
import BrowserDriverKit
import LifeboatCore
import SwiftUI

/// Demo mode has no real browser, so it has no browser window for the sidebar to dock beside.
/// This window stands in for one: it shows the title and address of the tab the pretend browser
/// has in front, and when it is moved or resized it tells the pretend window follower, exactly
/// as the Accessibility follower reports a real browser window. It exists only in demo mode and
/// says what it is.
@MainActor
public final class DemoBrowserWindow: NSObject, NSWindowDelegate {
    public let window: NSWindow
    private let world: DemoWorld
    private let screens: ScreenGeometry

    public init(world: DemoWorld, screens: ScreenGeometry = .system) {
        self.world = world
        self.screens = screens
        var frame = screens.appKitRect(from: DemoWorld.browserFrame)
        // Keep the stand-in on the screen, with room on its left for a docked sidebar.
        if let screen = screens.visibleFrames().first {
            let room = CGFloat(SidebarDocking.maximumWidth)
            frame.size.width = min(frame.width, max(480, screen.width - room - 40))
            frame.size.height = min(frame.height, screen.height - 60)
            frame.origin.x = min(max(screen.minX + CGFloat(SidebarDocking.defaultWidth) + 30, frame.origin.x), screen.maxX - frame.width - 10)
            frame.origin.y = min(max(screen.minY + 10, frame.origin.y), screen.maxY - frame.height - 10)
        }
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        window.title = "Pretend Browser (Lifeboat demo)"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        super.init()
        window.contentView = PanelHostingView(rootView: DemoBrowserView(model: world.model))
        window.delegate = self
    }

    public func show(activating: Bool = true) {
        if activating {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFrontRegardless()
        }
        report(.moved(frame))
    }

    public func close() {
        window.delegate = nil
        window.orderOut(nil)
    }

    /// The window's frame in the drivers' coordinates (origin at the top left of the main display).
    public var frame: WindowFrame {
        let rect = window.frame
        let height = screens.primary().height
        return WindowFrame(x: Double(rect.minX), y: Double(height - rect.maxY), width: Double(rect.width), height: Double(rect.height))
    }

    private func report(_ event: WindowFollowEvent) {
        world.follower.send(event)
    }

    public func windowDidMove(_ notification: Notification) { report(.moved(frame)) }
    public func windowDidResize(_ notification: Notification) { report(.resized(frame)) }
    public func windowDidMiniaturize(_ notification: Notification) { report(.minimized) }
    public func windowDidDeminiaturize(_ notification: Notification) { report(.restored(frame)) }
}

/// What the stand-in shows: a plain toolbar with the address of the tab in front, and a page
/// that says this is the demo.
public struct DemoBrowserView: View {
    private let model: LifeboatModel

    public init(model: LifeboatModel) {
        self.model = model
    }

    public var body: some View {
        ThemedRoot(spaceHex: model.activeSpace?.color, isTinted: false) {
            DemoBrowserBody(model: model)
        }
    }
}

private struct DemoBrowserBody: View {
    let model: LifeboatModel
    @Environment(\.lbTheme) private var theme
    @Environment(\.lbType) private var type

    var body: some View {
        let tab = model.currentTab
        VStack(spacing: 0) {
            HStack(spacing: LBSpacing.l) {
                Spacer().frame(width: 62)
                HStack(spacing: LBSpacing.m) {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(theme.textTertiary.color)
                    Text(tab.map { ArchiveAddress.short($0.url) } ?? "No tab in front")
                        .font(type.row).foregroundStyle(theme.textSecondary.color).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: 520)
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: LBRadius.row, style: .continuous).fill(theme.well.color))
                Spacer().frame(width: 62)
            }
            .padding(.horizontal, LBSpacing.l)
            .frame(height: 46)
            .background(theme.base.color)
            Hairline()
            VStack(spacing: LBSpacing.l) {
                if let tab {
                    SiteIcon(title: tab.title, url: tab.url, side: 56)
                    Text(tab.title.isEmpty ? ArchiveAddress.short(tab.url) : tab.title)
                        .font(.system(size: 26, weight: .semibold)).foregroundStyle(theme.textPrimary.color)
                        .multilineTextAlignment(.center)
                } else {
                    Image(systemName: "macwindow").font(.system(size: 40)).foregroundStyle(theme.textTertiary.color)
                }
                Text("This window stands in for a browser in the Lifeboat demo. The pages, tabs and Spaces are invented.")
                    .font(type.row).foregroundStyle(theme.textTertiary.color).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            .padding(LBSpacing.xxxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.window.color)
        }
        .ignoresSafeArea(.container, edges: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pretend browser window of the Lifeboat demo")
    }
}

/// How an address is written where there is little room.
enum ArchiveAddress {
    /// The address without its scheme, a leading "www." and a trailing slash.
    static func short(_ address: String) -> String {
        var text = address
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text.removeFirst(scheme.count)
            break
        }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }
}
