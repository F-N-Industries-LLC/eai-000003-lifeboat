import AppKit
import Carbon.HIToolbox
import LifeboatCore

/// Turns a `Shortcut` into what Carbon's hot key call wants: a virtual key code and modifier flags.
public enum HotKeyCode {
    /// Virtual key codes for the keys a shortcut may name. Letters and digits are the positions
    /// of the US layout, which is how every Mac app registers hot keys.
    static let keyCodes: [String: Int] = [
        "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E, "F": kVK_ANSI_F,
        "G": kVK_ANSI_G, "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J, "K": kVK_ANSI_K, "L": kVK_ANSI_L,
        "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O, "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R,
        "S": kVK_ANSI_S, "T": kVK_ANSI_T, "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X,
        "Y": kVK_ANSI_Y, "Z": kVK_ANSI_Z,
        "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5,
        "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
        "]": kVK_ANSI_RightBracket, "[": kVK_ANSI_LeftBracket, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote,
        ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "+": kVK_ANSI_Equal, "`": kVK_ANSI_Grave,
        "Space": kVK_Space, "Return": kVK_Return, "Tab": kVK_Tab, "Escape": kVK_Escape, "Delete": kVK_Delete,
        "ForwardDelete": kVK_ForwardDelete, "Left": kVK_LeftArrow, "Right": kVK_RightArrow, "Up": kVK_UpArrow,
        "Down": kVK_DownArrow, "Home": kVK_Home, "End": kVK_End, "PageUp": kVK_PageUp, "PageDown": kVK_PageDown,
        "F1": kVK_F1, "F2": kVK_F2, "F3": kVK_F3, "F4": kVK_F4, "F5": kVK_F5, "F6": kVK_F6, "F7": kVK_F7,
        "F8": kVK_F8, "F9": kVK_F9, "F10": kVK_F10, "F11": kVK_F11, "F12": kVK_F12, "F13": kVK_F13,
        "F14": kVK_F14, "F15": kVK_F15, "F16": kVK_F16, "F17": kVK_F17, "F18": kVK_F18, "F19": kVK_F19,
        "F20": kVK_F20,
    ]

    /// Nil for a key that has no fixed position on the keyboard.
    public static func keyCode(for shortcut: Shortcut) -> UInt32? {
        keyCodes[shortcut.key].map(UInt32.init)
    }

    public static func carbonModifiers(for shortcut: Shortcut) -> UInt32 {
        var flags = 0
        if shortcut.modifiers.contains(.control) { flags |= controlKey }
        if shortcut.modifiers.contains(.option) { flags |= optionKey }
        if shortcut.modifiers.contains(.shift) { flags |= shiftKey }
        if shortcut.modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    /// The key equivalent and modifier mask a menu item shows for the shortcut.
    public static func menuEquivalent(for shortcut: Shortcut) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if shortcut.modifiers.contains(.control) { flags.insert(.control) }
        if shortcut.modifiers.contains(.option) { flags.insert(.option) }
        if shortcut.modifiers.contains(.shift) { flags.insert(.shift) }
        if shortcut.modifiers.contains(.command) { flags.insert(.command) }
        let special: [String: UInt32] = [
            "Space": 0x20, "Return": 0x0D, "Tab": 0x09, "Escape": 0x1B, "Delete": 0x08,
            "ForwardDelete": UInt32(NSDeleteFunctionKey), "Left": UInt32(NSLeftArrowFunctionKey),
            "Right": UInt32(NSRightArrowFunctionKey), "Up": UInt32(NSUpArrowFunctionKey),
            "Down": UInt32(NSDownArrowFunctionKey), "Home": UInt32(NSHomeFunctionKey), "End": UInt32(NSEndFunctionKey),
            "PageUp": UInt32(NSPageUpFunctionKey), "PageDown": UInt32(NSPageDownFunctionKey),
        ]
        if let scalar = special[shortcut.key].flatMap(Unicode.Scalar.init) { return (String(Character(scalar)), flags) }
        if shortcut.key.hasPrefix("F"), let number = Int(shortcut.key.dropFirst()), (1...20).contains(number),
           let scalar = Unicode.Scalar(UInt32(NSF1FunctionKey + number - 1)) {
            return (String(Character(scalar)), flags)
        }
        return (shortcut.key.lowercased(), flags)
    }
}

/// Registers system-wide hot keys. Behind a protocol so the shortcut logic is tested without
/// taking keys away from whoever is using the Mac.
@MainActor
public protocol HotKeyRegistering: AnyObject {
    /// Registers a hot key. Returns false when the system refused (another app holds it, or the
    /// key has no code).
    @discardableResult
    func register(_ shortcut: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool
    func unregister(_ shortcut: Shortcut)
    func unregisterAll()
    var registered: Set<Shortcut> { get }
}

/// Hot keys through Carbon's `RegisterEventHotKey`, which needs no permission.
@MainActor
public final class CarbonHotKeyCenter: HotKeyRegistering {
    private struct Entry {
        var reference: EventHotKeyRef
        var handler: @MainActor () -> Void
        var shortcut: Shortcut
    }

    private var entries: [UInt32: Entry] = [:]
    private var ids: [Shortcut: UInt32] = [:]
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x4C42_4F54 // "LBOT"

    public init() {}

    public var registered: Set<Shortcut> { Set(ids.keys) }

    @discardableResult
    public func register(_ shortcut: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool {
        if let id = ids[shortcut] {
            entries[id]?.handler = handler
            return true
        }
        guard let keyCode = HotKeyCode.keyCode(for: shortcut) else { return false }
        installHandlerIfNeeded()
        let id = nextID
        nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, HotKeyCode.carbonModifiers(for: shortcut),
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        entries[id] = Entry(reference: reference, handler: handler, shortcut: shortcut)
        ids[shortcut] = id
        return true
    }

    public func unregister(_ shortcut: Shortcut) {
        guard let id = ids.removeValue(forKey: shortcut), let entry = entries.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(entry.reference)
    }

    public func unregisterAll() {
        for entry in entries.values { UnregisterEventHotKey(entry.reference) }
        entries.removeAll()
        ids.removeAll()
    }

    fileprivate func fire(_ id: UInt32) {
        entries[id]?.handler()
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            guard status == noErr else { return status }
            let id = hotKey.id
            let center = Unmanaged<CarbonHotKeyCenter>.fromOpaque(context).takeUnretainedValue()
            // Carbon delivers hot keys on the main thread.
            MainActor.assumeIsolated { center.fire(id) }
            return noErr
        }, 1, &spec, context, &eventHandler)
    }
}

/// A registrar that only remembers. `press` plays the part of the user.
@MainActor
public final class FakeHotKeyCenter: HotKeyRegistering {
    private var handlers: [Shortcut: @MainActor () -> Void] = [:]
    /// Shortcuts the fake refuses, as the system does when another app holds one.
    public var refused: Set<Shortcut> = []
    public private(set) var registrationCount = 0

    public init() {}

    public var registered: Set<Shortcut> { Set(handlers.keys) }

    @discardableResult
    public func register(_ shortcut: Shortcut, handler: @escaping @MainActor () -> Void) -> Bool {
        guard !refused.contains(shortcut), HotKeyCode.keyCode(for: shortcut) != nil else { return false }
        handlers[shortcut] = handler
        registrationCount += 1
        return true
    }

    public func unregister(_ shortcut: Shortcut) { handlers[shortcut] = nil }
    public func unregisterAll() { handlers.removeAll() }

    /// Presses a hot key. Returns false when nobody holds it (the key would go to the app in front).
    @discardableResult
    public func press(_ shortcut: Shortcut) -> Bool {
        guard let handler = handlers[shortcut] else { return false }
        handler()
        return true
    }
}

/// Which app is in front. The shell feeds this from NSWorkspace; the demo and the tests set it.
@MainActor
@Observable
public final class FrontmostApp {
    public var bundleIdentifier: String?
    /// True while Lifeboat itself is the active app.
    public var isLifeboat = false

    public init(bundleIdentifier: String? = nil, isLifeboat: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.isLifeboat = isLifeboat
    }
}

/// Keeps the system's hot keys in line with the command registry: every command's current
/// shortcut is registered, and when the user rebinds one, or switches a feature off, the hot keys
/// follow at once.
///
/// A few commands work everywhere (the command bar, showing the sidebar, a new mini window). The
/// rest are taken only while Lifeboat or a connected browser is in front, so that a shortcut like
/// Shift-Command-C keeps its meaning in every other app.
@MainActor
public final class GlobalShortcutController {
    /// Commands whose shortcut works whatever app is in front.
    public var everywhere: Set<String> = [
        CommandCatalog.ID.commandBarOpen, CommandCatalog.ID.sidebarToggle, CommandCatalog.ID.miniWindowNew,
    ]
    /// Shortcuts the system refused, by command, for settings to show.
    public private(set) var refused: [String: Shortcut] = [:]

    private let model: LifeboatModel
    private let registrar: any HotKeyRegistering
    private let frontmost: FrontmostApp
    private var loop: ObservationLoop?
    /// The key the browser's own "new tab" uses.
    static let newTab = Shortcut("Cmd+T")!

    public init(model: LifeboatModel, registrar: any HotKeyRegistering, frontmost: FrontmostApp) {
        self.model = model
        self.registrar = registrar
        self.frontmost = frontmost
    }

    public func start() {
        loop = ObservationLoop { [weak self] in self?.sync() }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        registrar.unregisterAll()
    }

    /// Whether Lifeboat or a connected browser is in front.
    private var isInScope: Bool {
        if frontmost.isLifeboat { return true }
        guard let bundle = frontmost.bundleIdentifier else { return false }
        return model.connections.contains { $0.isConnected && $0.descriptor.bundleIdentifier == bundle }
    }

    /// The shortcuts that should be registered right now, each with the command it runs.
    public var wanted: [Shortcut: String] {
        var result: [Shortcut: String] = [:]
        let inScope = isInScope
        for binding in model.shortcuts.bindings {
            guard binding.isActive, let shortcut = binding.shortcut else { continue }
            guard everywhere.contains(binding.command.id) || inScope else { continue }
            if result[shortcut] == nil { result[shortcut] = binding.command.id }
        }
        return result
    }

    /// Registers what is wanted and lets go of the rest. Runs by itself whenever the bindings,
    /// the feature switches, the connections or the app in front change.
    public func sync() {
        // Read through the observed settings, so that turning the Cmd+T option or a feature on
        // or off runs this again.
        _ = model.settings.commandBarReplacesNewTab
        let wanted = self.wanted
        let takesNewTab = model.commandBarTakesNewTab(frontmostBundleIdentifier: frontmost.bundleIdentifier)
        var keep = Set(wanted.keys)
        if takesNewTab { keep.insert(Self.newTab) }
        for shortcut in registrar.registered where !keep.contains(shortcut) {
            registrar.unregister(shortcut)
        }
        refused.removeAll()
        let model = self.model
        for (shortcut, commandID) in wanted {
            let ok = registrar.register(shortcut) {
                Task { @MainActor in _ = await model.handleShortcut(shortcut) }
            }
            if !ok { refused[commandID] = shortcut }
        }
        if takesNewTab, wanted[Self.newTab] == nil {
            let frontmost = self.frontmost
            registrar.register(Self.newTab) {
                Task { @MainActor in _ = await model.handleNewTabShortcut(frontmostBundleIdentifier: frontmost.bundleIdentifier) }
            }
        }
    }
}
