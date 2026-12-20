import AppKit
import Carbon.HIToolbox

/// A key-code + Carbon-modifier combination for a global hot key (from Wicher).
public struct HotKeyCombo: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32

    public init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    /// Default for the command palette: Control-Option-P. (⌃⌥Space is the system's next input source.)
    public static let paletteDefault = HotKeyCombo(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: UInt32(controlKey | optionKey))

    /// Default full-size toggle: Control-Option-Return.
    public static let fullSizeDefault = HotKeyCombo(keyCode: UInt32(kVK_Return), carbonModifiers: UInt32(controlKey | optionKey))

    /// The AppKit modifier flags equivalent.
    var eventModifierFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        return flags
    }

    /// Holds ⌘, ⌥ or ⌃. Shift alone does not count: ⇧+letter is just typing.
    var hasCommandModifier: Bool {
        !eventModifierFlags.isDisjoint(with: [.command, .option, .control])
    }

    /// Why `self` can't be a global shortcut, or nil if it can: a plain typing key without ⌘, ⌥ or
    /// ⌃ would be swallowed system-wide. Function keys are fine on their own.
    var problem: String? {
        !hasCommandModifier && !KeyCodeNames.isFunctionKey(keyCode) ? "Add ⌘, ⌥ or ⌃" : nil
    }

    /// Human-readable form, e.g. "⌃⌥↩".
    var displayString: String {
        var s = ""
        if carbonModifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        s += KeyCodeNames.name(for: keyCode)
        return s
    }
}

/// Registers Carbon global hot keys and dispatches presses to Swift closures.
///
/// The public `RegisterEventHotKey`: no event tap, no extra permission (from Wicher).
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var actions: [UInt32: @MainActor (Bool) -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var combos: [UInt32: HotKeyCombo] = [:]
    /// While suspended (a shortcut is being recorded), registrations are kept
    /// but not live, so pressing an existing shortcut reaches the recorder.
    private(set) var isSuspended = false
    private var nextID: UInt32 = 1
    private var handlerRef: EventHandlerRef?

    private init() { installHandler() }

    isolated deinit {
        refs.values.forEach { UnregisterEventHotKey($0) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    private func installHandler() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: OSType(kEventHotKeyReleased)),
        ]
        // `userData` carries `self` (unretained: the handler is removed in
        // `deinit`, before `self` goes away) rather than reaching for `shared`.
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<HotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           OSType(kEventParamDirectObject),
                                           OSType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hkID)
            if status == noErr {
                let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                // Installed on the application event target: delivered on main.
                MainActor.assumeIsolated { center.actions[hkID.id]?(pressed) }
            }
            return noErr
        }, 2, &specs, userData, &handlerRef)
    }

    /// Registers a combo. The handler is called with `true` on press and
    /// `false` on release. Returns an opaque id (nil if the OS rejected it).
    @discardableResult
    func register(_ combo: HotKeyCombo, handler: @escaping @MainActor (Bool) -> Void) -> UInt32? {
        let id = nextID
        nextID += 1
        if !isSuspended {
            guard let ref = registerCarbon(combo, id: id) else { return nil }
            refs[id] = ref
        }
        actions[id] = handler
        combos[id] = combo
        return id
    }

    func unregister(_ id: UInt32) {
        if let ref = refs[id] { UnregisterEventHotKey(ref) }
        refs[id] = nil
        actions[id] = nil
        combos[id] = nil
    }

    /// Takes every hot key off the system without forgetting it.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        refs.values.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    /// Puts every hot key back after `suspend()`.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        for (id, combo) in combos {
            refs[id] = registerCarbon(combo, id: id)
        }
    }

    private func registerCarbon(_ combo: HotKeyCombo, id: UInt32) -> EventHotKeyRef? {
        let hkID = EventHotKeyID(signature: OSType(0x4F4E4553 /* 'ONES' */), id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(combo.keyCode,
                                         combo.carbonModifiers,
                                         hkID,
                                         GetApplicationEventTarget(),
                                         0,
                                         &ref)
        guard status == noErr, let ref else {
            NSLog("OneStage: RegisterEventHotKey(%@) failed: %d", combo.displayString, status)
            return nil
        }
        return ref
    }
}

/// Key-code → label map for the shortcut display/recorder.
enum KeyCodeNames {
    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// Named keys whose label is not the character they type.
    private static let special: [Int: String] = [
        kVK_Tab: "Tab", kVK_Space: "Space", kVK_Return: "↩", kVK_Escape: "Esc",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadEnter: "⌤",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Help: "Help",
        kVK_ANSI_Grave: "`",
    ]

    static func isFunctionKey(_ keyCode: UInt32) -> Bool { functionKeys[Int(keyCode)] != nil }

    static func name(for keyCode: UInt32) -> String {
        if let name = functionKeys[Int(keyCode)] ?? special[Int(keyCode)] { return name }
        if let s = Self.characterForKeyCode(keyCode), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return s.uppercased()
        }
        return "Key \(keyCode)"
    }

    /// Best-effort translation of a key code to its character using the
    /// current keyboard layout.
    private static func characterForKeyCode(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = unsafeBitCast(layoutData, to: CFData.self) as Data
        var deadKeyState: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let result = data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return OSStatus(-1) }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            return UCKeyTranslate(layout,
                                  UInt16(keyCode),
                                  UInt16(kUCKeyActionDisplay),
                                  0,
                                  UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                  &deadKeyState,
                                  chars.count,
                                  &length,
                                  &chars)
        }
        guard result == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }
}
