import BrowserDriverKit
import Foundation

/// Decides which open tabs are due for the archive (F8 requirements 1 to 3). Pure: tabs, periods
/// and a time in, tabs out.
public enum AutoArchivePlanner {
    /// A tab can be archived by the automatic check only if all of this holds:
    /// it belongs to a Space, it is not the tab of a favorite or pinned item, it is not the tab
    /// showing in its window, it is not in a mini window (those have their own idle timer), a
    /// browser snapshot has confirmed it, and its address is a web address the archive can reopen.
    public static func isEligible(_ tab: LiveTab) -> Bool {
        tab.spaceId != nil && tab.itemId == nil && !tab.isActive && !tab.isInMiniWindow && tab.isConfirmed
            && AddressNormalizer.isWebAddress(tab.url)
    }

    /// When a tab becomes due, or nil when it never does as things stand.
    public static func dueDate(of tab: LiveTab, periods: [SpaceID: ArchivePeriod]) -> Date? {
        guard isEligible(tab), let space = tab.spaceId, let seconds = periods[space]?.seconds else { return nil }
        return tab.lastViewed.addingTimeInterval(seconds)
    }

    /// The tabs not viewed for their Space's archive period, longest unviewed first. A tab last
    /// viewed exactly one period ago is due.
    public static func dueTabs(_ tabs: [LiveTab], periods: [SpaceID: ArchivePeriod], now: Date) -> [LiveTab] {
        tabs.filter { tab in
            guard let due = dueDate(of: tab, periods: periods) else { return false }
            return due <= now
        }.sorted { $0.lastViewed != $1.lastViewed ? $0.lastViewed < $1.lastViewed : $0.ref.id < $1.ref.id }
    }

    /// The same check with what a paired extension reports taken into account (build document X7):
    /// a tab that is playing audio is never due, and the two tabs of a split view are due together
    /// or not at all.
    ///
    /// - Parameters:
    ///   - playing: the tabs that are making sound or have a player that is playing.
    ///   - splitPartners: for each tab shown side by side with another, that other tab.
    public static func dueTabs(_ tabs: [LiveTab], periods: [SpaceID: ArchivePeriod], now: Date, playing: Set<TabRef>,
                               splitPartners: [TabRef: TabRef]) -> [LiveTab] {
        let due = dueTabs(tabs, periods: periods, now: now).filter { !playing.contains($0.ref) }
        guard !splitPartners.isEmpty else { return due }
        let dueRefs = Set(due.map(\.ref))
        return due.filter { tab in
            guard let partner = splitPartners[tab.ref] else { return true }
            // The partner must be going too: due itself, and not playing.
            return dueRefs.contains(partner)
        }
    }

    /// The next moment a tab becomes due, for a scheduler that wants to sleep until then.
    public static func nextDueDate(_ tabs: [LiveTab], periods: [SpaceID: ArchivePeriod]) -> Date? {
        tabs.compactMap { dueDate(of: $0, periods: periods) }.min()
    }
}
