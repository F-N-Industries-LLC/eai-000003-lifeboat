import Foundation
import LifeboatCore

/// An invented Arc sidebar file for demo mode, the snapshots and the tests: three Spaces with
/// folders, pinned tabs and favorites, an unpinned tab, an Easel and a split view, laid out the
/// way shared/fixtures/arc/FORMAT.md describes Arc's `StorableSidebar.json`. Every address is an
/// example address; nothing comes from a real sidebar.
public enum DemoArcSidebar {
    struct Page {
        var title: String
        var url: String
    }

    enum Node {
        case page(Page)
        case folder(String, [Node])
    }

    struct SpaceSpec {
        var name: String
        var emoji: String?
        var color: (Double, Double, Double)
        var profile: String?
        var pinned: [Node]
        var unpinned: [Page]
    }

    static let spaces: [SpaceSpec] = [
        SpaceSpec(name: "Studio", emoji: "🎨", color: (0.55, 0.36, 0.96), profile: nil, pinned: [
            .page(Page(title: "Brief", url: "https://docs.example/studio/brief")),
            .folder("Clients", [
                .page(Page(title: "Harbor rebrand", url: "https://board.example/harbor")),
                .page(Page(title: "Tidewater site", url: "https://board.example/tidewater")),
                .folder("Invoices", [
                    .page(Page(title: "November", url: "https://billing.example/2026-11")),
                    .page(Page(title: "December", url: "https://billing.example/2026-12")),
                ]),
            ]),
            .page(Page(title: "Type specimens", url: "https://fonts.example/specimens")),
        ], unpinned: [Page(title: "Moodboard", url: "https://pins.example/moodboard")]),
        SpaceSpec(name: "Home", emoji: "🏡", color: (0.2, 0.6, 0.4), profile: nil, pinned: [
            .page(Page(title: "Groceries", url: "https://shop.example/list")),
            .folder("Garden", [
                .page(Page(title: "Seed calendar", url: "https://garden.example/calendar")),
                .page(Page(title: "Tomato blight", url: "https://garden.example/blight")),
            ]),
        ], unpinned: []),
        SpaceSpec(name: "Research", emoji: nil, color: (0.96, 0.62, 0.2), profile: "Profile 1", pinned: [
            .page(Page(title: "Reading list", url: "https://read.example/list")),
            .page(Page(title: "Papers", url: "https://papers.example/saved")),
            .page(Page(title: "Notes", url: "https://notes.example/research")),
        ], unpinned: [Page(title: "Search results", url: "https://search.example/?q=tides")]),
    ]

    static let favorites: [Page] = [
        Page(title: "Mail", url: "https://mailbox.example/inbox"),
        Page(title: "Calendar", url: "https://calendar.example/week"),
        Page(title: "Chat", url: "https://chat.example/"),
    ]

    /// The file's bytes.
    public static func data() -> Data {
        var counter = 0
        func nextID(_ prefix: String) -> String {
            counter += 1
            return String(format: "%@-0000-4000-8000-%012d", prefix, counter)
        }
        var items: [Any] = []
        func add(_ object: [String: Any]) {
            items.append(object["id"] as! String)
            items.append(object)
        }
        func tab(_ page: Page, parent: String) -> String {
            let id = nextID("A1A1A1A1")
            add(["id": id, "title": NSNull(), "parentID": parent, "childrenIds": [String](),
                 "data": ["tab": ["savedTitle": page.title, "savedURL": page.url]]])
            return id
        }
        // Folders are written depth first, each with its children's ids.
        func folder(_ title: String, _ children: [Node], parent: String) -> String {
            let id = nextID("B2B2B2B2")
            var childIDs: [String] = []
            for child in children {
                switch child {
                case .page(let page): childIDs.append(tab(page, parent: id))
                case .folder(let name, let grandchildren): childIDs.append(folder(name, grandchildren, parent: id))
                }
            }
            add(["id": id, "title": title, "parentID": parent, "childrenIds": childIDs, "data": ["list": [String: Any]()]])
            return id
        }

        // Favorites.
        let favoritesID = nextID("C3C3C3C3")
        let favoriteIDs = favorites.map { tab($0, parent: favoritesID) }
        add(["id": favoritesID, "title": NSNull(), "parentID": NSNull(), "childrenIds": favoriteIDs,
             "data": ["itemContainer": ["containerType": ["topApps": ["_0": ["default": true]]]]]])

        var spaceObjects: [Any] = []
        for spec in spaces {
            let spaceID = nextID("D4D4D4D4")
            let pinnedID = nextID("E5E5E5E5")
            let unpinnedID = nextID("F6F6F6F6")
            var pinnedChildren: [String] = []
            for child in spec.pinned {
                switch child {
                case .page(let page): pinnedChildren.append(tab(page, parent: pinnedID))
                case .folder(let name, let children): pinnedChildren.append(folder(name, children, parent: pinnedID))
                }
            }
            add(["id": pinnedID, "title": NSNull(), "parentID": NSNull(), "childrenIds": pinnedChildren,
                 "data": ["itemContainer": ["containerType": ["spaceItems": ["_0": spaceID]]]]])
            var unpinnedChildren = spec.unpinned.map { tab($0, parent: unpinnedID) }
            if spec.name == "Studio" {
                // An Easel and a split view, which an import counts and leaves out.
                let easel = nextID("A1A1A1A1")
                add(["id": easel, "title": "Sketches", "parentID": unpinnedID, "childrenIds": [String](),
                     "data": ["easel": ["easelID": easel]]])
                unpinnedChildren.append(easel)
                let split = nextID("A1A1A1A1")
                add(["id": split, "title": NSNull(), "parentID": unpinnedID, "childrenIds": [String](),
                     "data": ["splitView": ["layoutOrientation": "horizontal"]]])
                unpinnedChildren.append(split)
            }
            add(["id": unpinnedID, "title": NSNull(), "parentID": NSNull(), "childrenIds": unpinnedChildren,
                 "data": ["itemContainer": ["containerType": ["spaceItems": ["_0": spaceID]]]]])
            var space: [String: Any] = [
                "id": spaceID, "title": spec.name,
                "profile": spec.profile.map { ["custom": ["_0": ["directoryBasename": $0]]] as [String: Any] } ?? ["default": true],
                "containerIDs": ["pinned", pinnedID, "unpinned", unpinnedID],
            ]
            var custom: [String: Any] = [
                "windowTheme": ["primaryColorPalette": ["midTone": [
                    "red": spec.color.0, "green": spec.color.1, "blue": spec.color.2, "alpha": 1, "colorSpace": "extendedSRGB",
                ]]],
            ]
            if let emoji = spec.emoji { custom["iconType"] = ["emoji_v2": emoji] }
            space["customInfo"] = custom
            spaceObjects.append(spaceID)
            spaceObjects.append(space)
        }

        let root: [String: Any] = [
            "version": 1,
            "sidebar": ["containers": [
                ["global": [String: Any]()],
                ["spaces": spaceObjects, "items": items, "topAppsContainerIDs": [["default": true], favoritesID]],
            ]],
        ]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}

@MainActor
public extension DemoWorld {
    /// Puts the invented Arc sidebar where this world's model looks for Arc's own file, so setup
    /// offers the import and the import finds it without asking.
    func placeArcSidebar() throws {
        let url = model.environment.arcSidebarURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DemoArcSidebar.data().write(to: url, options: .atomic)
    }
}
