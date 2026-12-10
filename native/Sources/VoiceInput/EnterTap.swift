import CoreGraphics
import Foundation

/// Temporary .defaultTap that exists only while long-dictation lock is active.
/// It swallows Return/keypad-Enter so "press Enter to finish" doesn't type a
/// newline into the frontmost app. The permanent Hotkey tap stays .listenOnly;
/// this is the only tap that can consume events, and its lifetime is bounded
/// by the locked state (plus a <=150ms keyUp grace on the Enter that finishes
/// the session, so no orphan keyUp leaks).
final class EnterTap {
    var onEnter: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// nil = swallow all Enter events; non-nil = grace mode, swallow only the
    /// keyUp with this keycode, pass everything else.
    private var pendingKeyUp: Int64?
    private var lastEnterKeycode: Int64 = 36
    private var enterFired = false
    private let returnKey: Int64 = 36
    private let keypadEnter: Int64 = 76

    func start() {
        guard tap == nil else { return }
        pendingKeyUp = nil
        enterFired = false
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) |
            CGEventMask(1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            let me = Unmanaged<EnterTap>.fromOpaque(refcon!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = me.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return me.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: callback, userInfo: refcon) else {
            // Degraded but documented fallback: Enter types a newline, Right
            // Command still ends the session.
            NSLog("VoiceInput: EnterTap creation failed — Enter will not be swallowed")
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Tap callback (runs on the main thread; the run-loop source is on the
    /// main run loop). Only state flips here; invalidation is dispatched out.
    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let keycode = event.getIntegerValueField(.keyboardEventKeycode)

        if let pending = pendingKeyUp {
            // Grace mode: swallow exactly the one pending keyUp, pass all else.
            if type == .keyUp && keycode == pending {
                pendingKeyUp = nil
                let expected = tap
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.tap === expected else { return }
                    self.invalidate()
                }
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        guard keycode == returnKey || keycode == keypadEnter else {
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown && !enterFired {
            enterFired = true
            lastEnterKeycode = keycode
            DispatchQueue.main.async { [weak self] in self?.onEnter?() }
        }
        return nil  // swallow Enter keyDown and keyUp while locked
    }

    /// Finalize was triggered by Enter: keep the tap just long enough to also
    /// swallow the paired keyUp, then invalidate (150ms deadline fallback).
    func stopAfterPendingKeyUp() {
        guard tap != nil else { return }
        pendingKeyUp = lastEnterKeycode
        let expected = tap
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.tap === expected else { return }
            self.invalidate()
        }
    }

    /// Finalize by Right Command / timeout / daemon exit: no pending keyUp.
    func stop() {
        let expected = tap
        DispatchQueue.main.async { [weak self] in
            guard let self, self.tap === expected else { return }
            self.invalidate()
        }
    }

    private func invalidate() {
        guard let tap = tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        self.source = nil
        self.pendingKeyUp = nil
    }
}
