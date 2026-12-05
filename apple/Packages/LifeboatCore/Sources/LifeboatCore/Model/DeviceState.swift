import BrowserDriverKit
import Foundation

/// What a browser window is to Lifeboat.
public enum WindowRole: Hashable, Codable, Sendable {
    /// New tabs in this window belong to this Space.
    case space(SpaceID)
    /// An ordinary window seen before any Space existed. It joins a Space as soon as one can take it.
    case unassigned
    /// A mini window Lifeboat opened. Its tabs belong to no Space.
    case miniWindow
    /// An app-mode window Lifeboat did not open (an installed web app, for example). Never listed, never closed.
    case other
}

/// One browser window Lifeboat knows about. Nothing outside a browser reports which profile or
/// Space a window belongs to, so Lifeboat remembers it for the windows it opened and adopts the rest.
public struct TrackedWindow: Hashable, Codable, Sendable {
    public var ref: WindowRef
    public var role: WindowRole
    /// The profile directory the window was opened with. Nil when Lifeboat did not open it.
    public var profile: String?
    public var openedByLifeboat: Bool
    /// When this window was last seen as its browser's frontmost window.
    public var lastFrontAt: Date?

    public init(ref: WindowRef, role: WindowRole, profile: String? = nil, openedByLifeboat: Bool = false,
                lastFrontAt: Date? = nil) {
        self.ref = ref
        self.role = role
        self.profile = profile
        self.openedByLifeboat = openedByLifeboat
        self.lastFrontAt = lastFrontAt
    }
}

/// An open tab in a connected browser (the "Live tab" record of the build document).
public struct LiveTab: Hashable, Codable, Sendable, Identifiable {
    public var ref: TabRef
    /// The Space the tab belongs to. Nil for a mini window's tab and before any Space exists.
    public var spaceId: SpaceID?
    /// The favorite or pinned item this tab is the one tab of.
    public var itemId: ItemID?
    public var title: String
    public var url: String
    /// A name the user typed for this open tab. It survives page title changes.
    public var customTitle: String?
    /// Position in its window, from 0.
    public var index: Int
    /// True for the tab showing in its window.
    public var isActive: Bool
    public var isLoading: Bool
    /// When the tab last stopped or started being the one showing. See `BrowserSession.lastViewed(of:)`.
    public var lastViewed: Date
    public var firstSeen: Date
    public var isInMiniWindow: Bool
    /// False until a browser snapshot has shown the tab (it was opened by Lifeboat a moment ago).
    public var isConfirmed: Bool

    public var id: TabRef { ref }
    public var browser: BrowserID { ref.browser }
    public var window: WindowRef { ref.window }
    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return title.isEmpty ? url : title
    }

    public init(ref: TabRef, spaceId: SpaceID?, itemId: ItemID? = nil, title: String, url: String,
                customTitle: String? = nil, index: Int = 0, isActive: Bool = false, isLoading: Bool = false,
                lastViewed: Date, firstSeen: Date, isInMiniWindow: Bool = false, isConfirmed: Bool = true) {
        self.ref = ref
        self.spaceId = spaceId
        self.itemId = itemId
        self.title = title
        self.url = url
        self.customTitle = customTitle
        self.index = index
        self.isActive = isActive
        self.isLoading = isLoading
        self.lastViewed = lastViewed
        self.firstSeen = firstSeen
        self.isInMiniWindow = isInMiniWindow
        self.isConfirmed = isConfirmed
    }
}

/// A tab that was open when its browser quit or was disconnected. It is kept so the Space gets it
/// back: reopened when the user enters the Space, or matched again if the browser restores it itself.
public struct ParkedTab: Hashable, Codable, Sendable, Identifiable {
    public enum Reason: String, Codable, Sendable {
        /// The browser quit. Shown in the Space as a closed tab until it is reopened.
        case browserQuit
        /// The user disconnected the browser. Hidden until the browser is connected again.
        case disconnected
    }

    public var id: String
    public var browser: BrowserID
    public var spaceId: SpaceID?
    public var itemId: ItemID?
    public var title: String
    public var url: String
    public var customTitle: String?
    public var lastViewed: Date
    /// The tab's reference when it was parked, for a browser that is still running (a disconnect).
    public var lastRef: TabRef?
    public var reason: Reason

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return title.isEmpty ? url : title
    }
}

/// State that belongs to this device alone and is never written to a backup file: which Space is
/// active, which window belongs to which Space, the live tabs, and device preferences.
public struct DeviceState: Equatable, Codable, Sendable {
    public var setupCompleted: Bool
    public var activeSpaceId: SpaceID?
    /// Browser id to the Space that was last active with that home browser.
    public var lastActiveSpaceByBrowser: [String: SpaceID]
    public var windows: [TrackedWindow]
    public var tabs: [LiveTab]
    public var parked: [ParkedTab]
    /// Device preferences owned by the app layer (Dock icon hidden, start at login offered, window frames).
    public var preferences: JSONObject

    public init(setupCompleted: Bool = false, activeSpaceId: SpaceID? = nil,
                lastActiveSpaceByBrowser: [String: SpaceID] = [:], windows: [TrackedWindow] = [],
                tabs: [LiveTab] = [], parked: [ParkedTab] = [], preferences: JSONObject = [:]) {
        self.setupCompleted = setupCompleted
        self.activeSpaceId = activeSpaceId
        self.lastActiveSpaceByBrowser = lastActiveSpaceByBrowser
        self.windows = windows
        self.tabs = tabs
        self.parked = parked
        self.preferences = preferences
    }

    private enum CodingKeys: String, CodingKey {
        case setupCompleted, activeSpaceId, lastActiveSpaceByBrowser, windows, tabs, parked, preferences
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        setupCompleted = try container.decodeIfPresent(Bool.self, forKey: .setupCompleted) ?? false
        activeSpaceId = try container.decodeIfPresent(SpaceID.self, forKey: .activeSpaceId)
        lastActiveSpaceByBrowser = try container.decodeIfPresent([String: SpaceID].self, forKey: .lastActiveSpaceByBrowser) ?? [:]
        windows = try container.decodeIfPresent([TrackedWindow].self, forKey: .windows) ?? []
        tabs = try container.decodeIfPresent([LiveTab].self, forKey: .tabs) ?? []
        parked = try container.decodeIfPresent([ParkedTab].self, forKey: .parked) ?? []
        preferences = try container.decodeIfPresent(JSONObject.self, forKey: .preferences) ?? [:]
    }
}
