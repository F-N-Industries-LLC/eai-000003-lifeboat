import Foundation

/// Why a snapshot reply could not be used.
public enum SnapshotParseError: Error, Equatable, Sendable {
    /// The parallel lists disagree in length: a window or tab opened or closed between two of the
    /// script's Apple Events. Asking again gives a consistent answer.
    case inconsistent(String)
    /// Not the reply this driver's script produces.
    case malformed(String)
}

/// Reads the reply of `ChromiumScripts.snapshot`.
public enum ChromiumSnapshotParser {
    public struct Result: Equatable, Sendable {
        public var snapshot: BrowserSnapshot
        /// True when the browser reported ids as integers rather than text.
        public var idsAreNumeric: Bool
    }

    /// - Parameter appWindowIDs: windows this driver opened as chromeless mini windows. The
    ///   dictionary has no property that tells an app-mode window from an ordinary one.
    public static func parse(_ reply: ScriptValue, browser: BrowserID, appWindowIDs: Set<String> = []) throws -> Result {
        guard let top = reply.listValue, let marker = top.first?.textValue else {
            throw SnapshotParseError.malformed("not a list")
        }
        if marker == ScriptReply.notRunning {
            return Result(snapshot: .notRunning(browser), idsAreNumeric: false)
        }
        guard marker == ChromiumScripts.snapshotMarker else {
            throw SnapshotParseError.malformed("unknown marker")
        }
        guard top.count == 3 || top.count == 13 else {
            throw SnapshotParseError.malformed("\(top.count) parts")
        }
        guard let allIndexes = top[2].listValue else { throw SnapshotParseError.malformed("window indexes") }
        if top.count == 3 {
            return Result(snapshot: BrowserSnapshot(browser: browser, isRunning: true, windows: []), idsAreNumeric: false)
        }

        func column(_ index: Int, _ name: String) throws -> [ScriptValue] {
            guard let values = top[index].listValue else { throw SnapshotParseError.malformed(name) }
            return values
        }
        let ids = try column(3, "window ids")
        let indexes = try column(4, "window indexes")
        let modes = try column(5, "window modes")
        let bounds = try column(6, "window bounds")
        let minimized = try column(7, "minimized flags")
        let activeIndexes = try column(8, "active tab indexes")
        let tabIDs = try column(9, "tab ids")
        let tabTitles = try column(10, "tab titles")
        let tabURLs = try column(11, "tab addresses")
        let tabLoading = try column(12, "tab loading flags")

        let count = ids.count
        for (name, values) in [("indexes", indexes), ("modes", modes), ("bounds", bounds), ("minimized", minimized),
                               ("active tab indexes", activeIndexes), ("tab ids", tabIDs), ("tab titles", tabTitles),
                               ("tab addresses", tabURLs), ("tab loading flags", tabLoading)] where values.count != count {
            throw SnapshotParseError.inconsistent("\(count) windows but \(values.count) \(name)")
        }

        // The front browser window is the one with the lowest index among all of them, Incognito
        // included. When that one is Incognito, no ordinary window is marked frontmost.
        let frontIndex = allIndexes.compactMap(\.intValue).min()
        var idsAreNumeric = false
        var windows: [WindowSnapshot] = []
        windows.reserveCapacity(count)

        for position in 0..<count {
            // Asked for ordinary windows only; checked again here so that nothing else can pass
            // even if a browser's `whose` filter misbehaves.
            guard let mode = modes[position].textValue,
                  mode.trimmingCharacters(in: .whitespaces).lowercased() == "normal" else { continue }
            guard let windowID = ids[position].textValue, !windowID.isEmpty else {
                throw SnapshotParseError.malformed("window id")
            }
            if case .integer = ids[position] { idsAreNumeric = true }

            guard let thisTabIDs = tabIDs[position].listValue, let thisTitles = tabTitles[position].listValue,
                  let thisURLs = tabURLs[position].listValue, let thisLoading = tabLoading[position].listValue else {
                throw SnapshotParseError.malformed("tabs of window \(position + 1)")
            }
            guard thisTitles.count == thisTabIDs.count, thisURLs.count == thisTabIDs.count,
                  thisLoading.count == thisTabIDs.count else {
                throw SnapshotParseError.inconsistent("tab lists of window \(position + 1) differ in length")
            }
            // A window with no tab is being created or torn down. It will be whole, or gone, next time.
            guard !thisTabIDs.isEmpty else { continue }

            let activeIndex = activeIndexes[position].intValue ?? 0
            var tabs: [TabSnapshot] = []
            tabs.reserveCapacity(thisTabIDs.count)
            for tabPosition in 0..<thisTabIDs.count {
                guard let tabID = thisTabIDs[tabPosition].textValue, !tabID.isEmpty else {
                    throw SnapshotParseError.malformed("tab id")
                }
                tabs.append(TabSnapshot(
                    ref: TabRef(browser: browser, windowID: windowID, id: tabID),
                    index: tabPosition,
                    title: thisTitles[tabPosition].textValue ?? "",
                    url: thisURLs[tabPosition].textValue ?? "",
                    isActive: tabPosition + 1 == activeIndex,
                    isLoading: thisLoading[tabPosition].boolValue ?? false))
            }

            let index = indexes[position].intValue
            windows.append(WindowSnapshot(
                ref: WindowRef(browser: browser, id: windowID),
                kind: appWindowIDs.contains(windowID) ? .app : .normal,
                tabs: tabs,
                frame: frame(from: bounds[position]),
                isFrontmost: index != nil && index == frontIndex,
                isMinimized: minimized[position].boolValue ?? false))
        }
        return Result(snapshot: BrowserSnapshot(browser: browser, isRunning: true, windows: windows), idsAreNumeric: idsAreNumeric)
    }

    /// `{left, top, right, bottom}` to a frame. Both dictionaries measure from the top left of the main display.
    static func frame(from value: ScriptValue) -> WindowFrame? {
        guard let parts = value.listValue, parts.count == 4 else { return nil }
        let numbers = parts.compactMap(\.doubleValue)
        guard numbers.count == 4 else { return nil }
        let width = numbers[2] - numbers[0]
        let height = numbers[3] - numbers[1]
        guard width >= 0, height >= 0 else { return nil }
        return WindowFrame(x: numbers[0], y: numbers[1], width: width, height: height)
    }
}
