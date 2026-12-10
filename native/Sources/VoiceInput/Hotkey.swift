import CoreGraphics
import Foundation

/// Push-to-talk on Right Command via a listen-only CGEventTap on flagsChanged
/// events. Creating the tap takes Accessibility (which covers listening), or
/// Input Monitoring if the user turned that on by themselves.
final class Hotkey {
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Fires once per press of Cmd+Shift+L (language cycle shortcut).
    var onLanguageToggle: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var held = false
    private var languageKeyHeld = false
    private let lKey: Int64 = 37           // kVK_ANSI_L

    /// Right ⌘ (flagsChanged) and Cmd+Shift+L (keyDown/keyUp).
    private static let eventMask = CGEventMask(1 << CGEventType.flagsChanged.rawValue) |
        CGEventMask(1 << CGEventType.keyDown.rawValue) |
        CGEventMask(1 << CGEventType.keyUp.rawValue)

    /// Tries once to create a listen-only tap on the hotkey's events and
    /// releases it at once (it is never enabled or added to a run loop).
    /// Returns whether the tap could be created. Used by the permission
    /// status child, and only with Accessibility on: without any permission
    /// the attempt could bring up a system dialog (WWDC 2019 session 701),
    /// and no dialog may come up by itself.
    @discardableResult static func attemptListenTap() -> Bool {
        let callback: CGEventTapCallBack = { _, _, event, _ in Unmanaged.passUnretained(event) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: eventMask, callback: callback, userInfo: nil) else { return false }
        CFMachPortInvalidate(tap)
        return true
    }

    @discardableResult func start() -> Bool {
        if tap != nil { return true }
        let mask = Self.eventMask
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<Hotkey>.fromOpaque(refcon!).takeUnretainedValue()
            // macOS disables the tap on timeout or secure input; re-enable or
            // the hotkey silently dies until app restart.
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            me.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: callback, userInfo: refcon) else {
            NSLog("VoiceInput: event tap failed — Accessibility is needed")
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    @discardableResult func restart() -> Bool {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        held = false
        languageKeyHeld = false
        return start()
    }

    var isListening: Bool { tap != nil }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .flagsChanged {
            switch RightCommandHotkey.edge(keycode: event.getIntegerValueField(.keyboardEventKeycode),
                                           flags: event.flags.rawValue, held: held) {
            case .press?:
                held = true
                DispatchQueue.main.async { self.onPress?() }
            case .release?:
                held = false
                DispatchQueue.main.async { self.onRelease?() }
            case nil:
                break
            }
            return
        }

        guard event.getIntegerValueField(.keyboardEventKeycode) == lKey else { return }
        let flags = event.flags
        let comboDown = flags.contains(.maskCommand) && flags.contains(.maskShift)
        if type == .keyDown && comboDown && !languageKeyHeld {
            languageKeyHeld = true
            DispatchQueue.main.async { self.onLanguageToggle?() }
        } else if type == .keyUp {
            languageKeyHeld = false
        }
    }
}
