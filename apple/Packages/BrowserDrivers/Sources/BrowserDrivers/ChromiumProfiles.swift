import Foundation

/// Reads a Chromium browser's own list of profiles from its "Local State" file
/// (`profile.info_cache`). Read only: the file is opened, parsed and closed, never written.
public enum ChromiumProfileReader {
    /// The profiles in the order the browser's profile picker lists them, under the names it shows.
    /// Empty when the file is missing, unreadable or not what is expected; never an error, because a
    /// browser that has not been started once has no such file.
    public static func profiles(localStateURL: URL) -> [BrowserProfile] {
        guard let data = try? Data(contentsOf: localStateURL, options: .mappedIfSafe) else { return [] }
        return profiles(localState: data)
    }

    public static func profiles(localState data: Data) -> [BrowserProfile] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let cache = profile["info_cache"] as? [String: Any] else { return [] }

        struct Entry {
            var directory: String
            var localName: String
            var accountName: String
            var usesDefaultName: Bool
        }
        var entries: [Entry] = []
        for (directory, value) in cache {
            guard let info = value as? [String: Any] else { continue }
            // Guest, System and short-lived profiles never appear in the browser's own list.
            if directory == "Guest Profile" || directory == "System Profile" { continue }
            if info["is_omitted_from_profile_list"] as? Bool == true || info["is_ephemeral"] as? Bool == true { continue }
            // A directory name becomes a command-line argument: nothing that could start a switch or leave the folder.
            guard isSafeDirectoryName(directory) else { continue }
            let localName = text(info["name"])
            let given = text(info["gaia_given_name"])
            entries.append(Entry(
                directory: directory,
                localName: localName,
                accountName: given.isEmpty ? text(info["gaia_name"]) : given,
                usesDefaultName: info["is_using_default_name"] as? Bool ?? false))
        }

        // Chromium's own rule for the name it shows (ProfileAttributesEntry::GetName): the local name
        // when there is no account; the account's name when the local name is the default "Person N"
        // or says the same thing; otherwise both, as "Account (Local)". Two profiles of one account
        // always show their local names so they can be told apart.
        var accountCounts: [String: Int] = [:]
        for entry in entries where !entry.accountName.isEmpty {
            accountCounts[entry.accountName.lowercased(), default: 0] += 1
        }
        func shownName(_ entry: Entry) -> String {
            if entry.accountName.isEmpty { return entry.localName.isEmpty ? entry.directory : entry.localName }
            if entry.localName.isEmpty || entry.localName.caseInsensitiveCompare(entry.accountName) == .orderedSame {
                return entry.accountName
            }
            let shared = (accountCounts[entry.accountName.lowercased()] ?? 0) > 1
            if entry.usesDefaultName && !shared { return entry.accountName }
            return "\(entry.accountName) (\(entry.localName))"
        }

        let pickerOrder = (profile["profiles_order"] as? [Any])?.compactMap { $0 as? String } ?? []
        var rank: [String: Int] = [:]
        for (position, directory) in pickerOrder.enumerated() where rank[directory] == nil { rank[directory] = position }

        let named = entries.map { (entry: $0, name: shownName($0)) }
        let sorted = named.sorted { left, right in
            switch (rank[left.entry.directory], rank[right.entry.directory]) {
            case let (l?, r?): return l < r
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none):
                let order = left.name.localizedCaseInsensitiveCompare(right.name)
                return order == .orderedSame ? left.entry.directory < right.entry.directory : order == .orderedAscending
            }
        }
        return sorted.map { BrowserProfile(directory: $0.entry.directory, name: $0.name) }
    }

    /// True for a name that can be passed as `--profile-directory=<name>` without surprises.
    public static func isSafeDirectoryName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, name != ".", name != "..", !name.hasPrefix("-") else { return false }
        return !name.unicodeScalars.contains { scalar in
            scalar == "/" || scalar == "\\" || scalar == ":" || scalar.value < 0x20 || scalar.value == 0x7F
        }
    }

    private static func text(_ value: Any?) -> String {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
