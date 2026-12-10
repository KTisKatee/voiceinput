import Foundation

/// Decisions made at launch and while waiting for permissions, and when the
/// start cue of a hotkey press plays. Foundation only, so
/// native/tests/helpers can compile and check them without AppKit.

/// Which speech model to use when the app starts.
enum StartupModel {
    enum Decision: Equatable {
        /// Use this model. `remember` means it was picked here and is to be
        /// saved as the user's choice (VISelectedModel).
        case use(String, remember: Bool)
        /// Fresh install with no model on this Mac: ask the user.
        case ask
    }

    /// - saved: the stored choice (VISelectedModel), if any.
    /// - onDisk: models already on this Mac: a complete downloaded model, or
    ///   a model directory inside the app (a full build; an incomplete one
    ///   is reported later instead of downloading).
    /// - buildDefault: the build's default model (Info.plist VIModelName).
    /// - choices: the selectable models.
    /// A valid saved choice always wins. Otherwise a model already on disk
    /// is used without asking and without downloading; with both on disk,
    /// the build default.
    static func decide(saved: String?, onDisk: [String], buildDefault: String, choices: [String]) -> Decision {
        if let saved, choices.contains(saved) { return .use(saved, remember: false) }
        let present = choices.filter { onDisk.contains($0) }
        if present.contains(buildDefault) { return .use(buildDefault, remember: true) }
        if let first = present.first { return .use(first, remember: true) }
        return .ask
    }
}

/// Only two permissions are needed: Microphone and Accessibility.
/// Accessibility covers listening to the keyboard too, so the hotkey's
/// listen-only event tap works without Input Monitoring (Apple DTS,
/// developer forums thread 828052: Accessibility "grants both 'post' and
/// 'listen'"); the app never asks for Input Monitoring.
///
/// A running process does not always see a permission turned on in System
/// Settings. AXIsProcessTrusted is live, and the app first retries the tap
/// in this process on every permission check; but the tap may still fail
/// here, and the Microphone status may stay stale. A short-lived child
/// process (the app's own executable with `statusArgument`) sees the
/// current state, so the app asks it, and relaunches itself when the child
/// can do what this process cannot.
enum PermissionRelaunch {
    static let statusArgument = "--vi-permission-status"
    static let waitArgument = "--vi-wait-for-pid"
    static let relaunchedArgument = "--vi-permission-relaunch"
    static let hideDownloadWindowArgument = "--vi-download-window-hidden"
    static let backgroundDownloadArgument = "--vi-background-download"
    private static let statusPrefix = "VIPermissions"

    /// The two permissions the user turns on (the Permissions window and
    /// the menu).
    struct Snapshot: Equatable {
        var microphone: Bool
        var accessibility: Bool
    }

    enum Permission: String, CaseIterable {
        case microphone, accessibility
    }

    /// What a process can use: the microphone is authorized, and the
    /// hotkey's listen-only event tap can be created (in this process: it
    /// is running).
    struct Abilities: Equatable {
        var microphone: Bool
        var hotkey: Bool
    }

    /// One line printed by the status child process.
    static func format(_ abilities: Abilities) -> String {
        func flag(_ value: Bool) -> String { value ? "1" : "0" }
        return "\(statusPrefix) microphone=\(flag(abilities.microphone)) hotkey=\(flag(abilities.hotkey))"
    }

    /// Parse the child's output; nil when it is not exactly one status line.
    static func parse(_ output: String) -> Abilities? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else { return nil }
        let words = lines[0].split(separator: " ")
        guard words.count == 3, words[0] == statusPrefix else { return nil }
        var values: [String: Bool] = [:]
        for word in words.dropFirst() {
            let pair = word.split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, pair[1] == "0" || pair[1] == "1" else { return nil }
            values[String(pair[0])] = pair[1] == "1"
        }
        guard values.count == 2, let microphone = values["microphone"], let hotkey = values["hotkey"] else { return nil }
        return Abilities(microphone: microphone, hotkey: hotkey)
    }

    /// How long the hotkey tap is retried in this process after
    /// Accessibility is on here before a child process is asked about it.
    static let inProcessTapGrace: TimeInterval = 3

    /// Accessibility is on here, yet the hotkey tap has failed in this
    /// process for at least inProcessTapGrace.
    /// - tapFailingSince: the first failed attempt with Accessibility on, in
    ///   the current run of failures (nil once the tap runs).
    static func hotkeyStuck(accessibility: Bool, listening: Bool, tapFailingSince: Date?, now: Date) -> Bool {
        guard accessibility, !listening, let since = tapFailingSince else { return false }
        return now.timeIntervalSince(since) >= inProcessTapGrace
    }

    /// Whether to ask a fresh child process: while the Microphone is missing
    /// here, or while the hotkey is stuck (see hotkeyStuck). Accessibility
    /// itself is seen live here and needs no child.
    static func needsFreshCheck(microphone: Bool, hotkeyStuck: Bool) -> Bool {
        !microphone || hotkeyStuck
    }

    /// What a relaunch would fix: the Microphone the child sees granted and
    /// this process does not; Accessibility when the hotkey is stuck here
    /// and the child can create its tap.
    static func staleGrants(microphone: Bool, hotkeyStuck: Bool, fresh: Abilities) -> Set<Permission> {
        var stale = Set<Permission>()
        if fresh.microphone && !microphone { stale.insert(.microphone) }
        if fresh.hotkey && hotkeyStuck { stale.insert(.accessibility) }
        return stale
    }

    struct Conditions {
        var staleGrants: Set<Permission>
        /// Stale grants an earlier relaunch was already started for (passed
        /// on with `relaunchedArgument`). Relaunching again for the same ones
        /// would not help and could loop.
        var triedBefore: Set<Permission>
        /// Push-to-talk held, the double-tap window open, or long dictation
        /// running or finishing.
        var recording: Bool
        /// A transcription sent to the daemon and not answered yet.
        var transcriptionsPending: Bool
        /// An alert or other modal window is up.
        var modalOpen: Bool
    }

    /// Relaunch only when it fixes something new and loses nothing. A model
    /// download does not block it: the new instance resumes the partial files.
    static func shouldRelaunch(_ conditions: Conditions) -> Bool {
        !conditions.staleGrants.subtracting(conditions.triedBefore).isEmpty &&
            !conditions.recording && !conditions.transcriptionsPending && !conditions.modalOpen
    }

    /// Whether what a permission relaunch was for works in the new
    /// instance: the Microphone is authorized; for Accessibility, it is on
    /// and the hotkey tap runs.
    static func relaunchWorked(_ permission: Permission, _ snapshot: Snapshot, hotkeyListening: Bool) -> Bool {
        switch permission {
        case .microphone: return snapshot.microphone
        case .accessibility: return snapshot.accessibility && hotkeyListening
        }
    }

    /// Whether the relaunched instance is brought to the front as it
    /// starts: when it is a permission relaunch (`tried` not empty), as it
    /// then opens the Permissions window (PermissionGuide.atLaunch), which
    /// would otherwise stay behind System Settings.
    static func activatesNewInstance(tried: Set<Permission>) -> Bool {
        !tried.isEmpty
    }

    /// Arguments for the new instance: wait for this one to exit, the
    /// permissions relaunched for so far (sorted, comma-separated), and the
    /// model of a download running in the background, which the new
    /// instance resumes with its window closed.
    static func relaunchArguments(pid: Int32, tried: Set<Permission>, hideDownloadWindow: Bool,
                                  backgroundDownload: String? = nil) -> [String] {
        var arguments = [waitArgument, String(pid)]
        if !tried.isEmpty {
            arguments += [relaunchedArgument, tried.map(\.rawValue).sorted().joined(separator: ",")]
        }
        if hideDownloadWindow { arguments.append(hideDownloadWindowArgument) }
        if let backgroundDownload { arguments += [backgroundDownloadArgument, backgroundDownload] }
        return arguments
    }

    /// The model a relaunch asks this instance to go on downloading in the
    /// background; nil when none, or when it is not one of `choices`.
    static func backgroundDownload(in arguments: [String], choices: [String]) -> String? {
        guard let index = arguments.firstIndex(of: backgroundDownloadArgument), index + 1 < arguments.count,
              choices.contains(arguments[index + 1]) else { return nil }
        return arguments[index + 1]
    }

    /// The permissions an earlier relaunch was started for; empty when this
    /// instance was not started that way. Unknown names are ignored.
    static func triedBefore(in arguments: [String]) -> Set<Permission> {
        guard let index = arguments.firstIndex(of: relaunchedArgument), index + 1 < arguments.count else { return [] }
        return Set(arguments[index + 1].split(separator: ",").compactMap { Permission(rawValue: String($0)) })
    }

    /// The pid after `waitArgument`: the instance that started this one and
    /// is quitting. This instance starts its hotkey only after it is gone.
    static func waitPID(in arguments: [String]) -> Int32? {
        guard let index = arguments.firstIndex(of: waitArgument), index + 1 < arguments.count,
              let pid = Int32(arguments[index + 1]), pid > 0 else { return nil }
        return pid
    }
}

/// What a model switch in the Speech Model menu does while a download may be
/// running, and what that download does when it ends.
enum ModelSwitch {
    enum Action: Equatable {
        /// No download running: load the target, downloading it if needed.
        case load
        /// The target is the model being downloaded: keep the download and
        /// wait for it (nothing restarts).
        case followDownload
        /// The target is already on this Mac: load it now. The running
        /// download goes on in the background.
        case loadKeepingDownload
        /// The target needs a download too (so neither model is on this
        /// Mac): stop the running download (its partial files stay), then
        /// load the target.
        case cancelDownloadThenLoad
    }

    /// - downloading: the model a running download is for, nil if none.
    static func action(target: String, targetOnDisk: Bool, downloading: String?) -> Action {
        guard let downloading else { return .load }
        if downloading == target { return .followDownload }
        return targetOnDisk ? .loadKeepingDownload : .cancelDownloadThenLoad
    }

    enum Finish: Equatable {
        /// A switch stopped this download and waits for it: load the
        /// selected model now.
        case loadSelected
        /// The download is for the selected model: start it (on success) or
        /// report the failure.
        case useDownloaded
        /// The user switched to another, downloaded model meanwhile. The
        /// choice stays; the finished model is only marked downloaded.
        case keepInBackground
    }

    static func finish(model: String, selected: String, switchWaiting: Bool) -> Finish {
        if switchWaiting { return .loadSelected }
        return model == selected ? .useDownloaded : .keepInBackground
    }
}

/// The menu line for a download of a model that is not the selected one.
enum BackgroundDownload {
    /// How the last background download ended without a model.
    enum Stop: Equatable {
        /// "Cancel Download": the partial files stay; the line resumes it.
        case paused
        /// Failed; the line reopens the window, which offers Retry.
        case failed
    }

    enum Line: Equatable {
        case hidden
        /// Running: "…: 42%, click to view" opens the window.
        case downloading
        /// Click resumes the download.
        case paused
        /// Click opens the window with the reason and Retry.
        case failed
    }

    /// - model: the model of the current or last download, nil if none.
    /// - selected: the model chosen in the menu.
    /// - running: a download thread for `model` is still running.
    /// - stopping: it was told to stop (Cancel Download or a model switch)
    ///   and has not ended yet.
    /// - stopped: how the last download of `model` ended, if it did not
    ///   finish (nil once it is running again or finished).
    static func line(model: String?, selected: String, running: Bool, stopping: Bool, stopped: Stop?) -> Line {
        guard let model, model != selected else { return .hidden }
        if running { return stopping ? .hidden : .downloading }
        switch stopped {
        case .paused: return .paused
        case .failed: return .failed
        case nil: return .hidden
        }
    }
}

/// The Permissions window: when it opens, what it says and when it closes
/// itself. Both permissions are required: Microphone (recording) and
/// Accessibility (the Right ⌘ hotkey and typing the text at the cursor).
/// Without Accessibility the text only lands on the clipboard, a fallback
/// for a permission revoked later, not a way to use the app.
enum PermissionGuide {
    static func requiredGranted(_ snapshot: PermissionRelaunch.Snapshot) -> Bool {
        snapshot.microphone && snapshot.accessibility
    }

    enum LaunchAction: Equatable {
        case none
        /// A permission is missing: show the window.
        case show
        /// Relaunched because a permission was granted, and all of them are
        /// there now: show "ready" so the user sees the relaunch worked; it
        /// closes itself.
        case showAllSet
    }

    /// - relaunchedForPermissions: this instance was started by a
    ///   permission relaunch (PermissionRelaunch.triedBefore is not empty).
    static func atLaunch(_ snapshot: PermissionRelaunch.Snapshot, relaunchedForPermissions: Bool) -> LaunchAction {
        if !requiredGranted(snapshot) { return .show }
        return relaunchedForPermissions ? .showAllSet : .none
    }

    /// What the window shows.
    enum Page: Equatable {
        /// The checklist: a permission is missing.
        case checklist
        /// "Ready to use": both are on. It closes itself (see
        /// DoneClose).
        case done
    }

    static func page(_ snapshot: PermissionRelaunch.Snapshot) -> Page {
        requiredGranted(snapshot) ? .done : .checklist
    }

    /// How many of the two permissions are on (the progress bar).
    static func requiredProgress(_ snapshot: PermissionRelaunch.Snapshot) -> Int {
        (snapshot.microphone ? 1 : 0) + (snapshot.accessibility ? 1 : 0)
    }

    static let requiredCount = 2

    /// How full the progress bar is, 0 to 1: full on the "ready" page.
    static func progressFraction(_ snapshot: PermissionRelaunch.Snapshot) -> Double {
        Double(requiredProgress(snapshot)) / Double(requiredCount)
    }

    enum RowStyle: Equatable {
        /// Green icon and "✓ On", no button.
        case granted
        /// Coral outline and a coral Turn On button.
        case requiredMissing
    }

    static func rowStyle(_ permission: PermissionRelaunch.Permission,
                         _ snapshot: PermissionRelaunch.Snapshot) -> RowStyle {
        let on: Bool
        switch permission {
        case .microphone: on = snapshot.microphone
        case .accessibility: on = snapshot.accessibility
        }
        return on ? .granted : .requiredMissing
    }

    /// When the "ready" page closes itself: about 5 s after it shows. The
    /// pointer over the window pauses that; once it leaves, the page closes
    /// 2 s later. OK closes it at once.
    enum DoneClose {
        static let firstDelay: TimeInterval = 5
        static let afterHoverDelay: TimeInterval = 2

        /// The close timer to start now: nil while the pointer is over the
        /// window (paused). hoveredBefore: the pointer was over the window
        /// since the page showed.
        static func delay(hovering: Bool, hoveredBefore: Bool) -> TimeInterval? {
            if hovering { return nil }
            return hoveredBefore ? afterHoverDelay : firstDelay
        }
    }

    /// Whether a permission line in the menu is about the same permissions
    /// as before: the menu is rebuilt only when it changes.
    struct MenuState: Equatable {
        var missing: [PermissionRelaunch.Permission]
        var restart: Bool
    }

    /// What starts a permission request.
    enum Trigger: Equatable {
        /// App launch, including a permission relaunch.
        case launch
        /// The periodic permission check.
        case statusCheck
        /// A Turn On button or an "Open … settings" menu item.
        case userClick
    }

    enum RequestAction: Equatable {
        case nothing
        /// The system Microphone prompt (no System Settings).
        case microphonePrompt
        /// The system Accessibility request alone (no System Settings): its
        /// prompt has an Open System Settings button that goes to the right
        /// page, with VoiceInput already in the list.
        case accessibilityPrompt
        /// System Settings at the permission's page.
        case openSettings
    }

    /// How long after the Accessibility request a click on it again opens
    /// System Settings instead.
    static let accessibilityPromptWait: TimeInterval = 3

    /// No system permission prompt ever comes up by itself: only a click on
    /// a permission does anything.
    /// - accessibilityPromptedAt: when the system Accessibility request was
    ///   made in this run, nil if not yet.
    ///
    /// Accessibility: the first click makes the system request only. macOS
    /// prompts only while the permission is undecided, and no public API
    /// tells whether it was denied before (AXIsProcessTrusted is just on or
    /// off; the TCC database is not readable without Full Disk Access). So a
    /// later click, at least accessibilityPromptWait after the request with
    /// the permission still off, opens System Settings: if the prompt did
    /// not come up (denied before), the second click still does something.
    /// A click sooner than that does nothing (the prompt may be up).
    static func requestAction(_ permission: PermissionRelaunch.Permission, trigger: Trigger,
                              microphone: MicrophoneStatus, microphoneRequestPending: Bool,
                              accessibilityPromptedAt: Date?, now: Date) -> RequestAction {
        guard trigger == .userClick else { return .nothing }
        switch permission {
        case .microphone:
            switch microphoneButton(microphone, requestPending: microphoneRequestPending) {
            case .request: return .microphonePrompt
            case .none: return .nothing
            case .openSettings: return .openSettings
            }
        case .accessibility:
            guard let prompted = accessibilityPromptedAt else { return .accessibilityPrompt }
            return now.timeIntervalSince(prompted) >= accessibilityPromptWait ? .openSettings : .nothing
        }
    }

    /// Whether this permission check turned a permission on (off at the
    /// previous check, on now). Only then is the Permissions window brought
    /// to the front, once: not on every check, and not after the user closed
    /// it unless a permission changes again.
    /// - before: the previous check, nil at the first check (the launch
    ///   decides then, see atLaunch).
    static func gainedPermission(before: PermissionRelaunch.Snapshot?,
                                 after: PermissionRelaunch.Snapshot) -> Bool {
        guard let before else { return false }
        return (!before.microphone && after.microphone) || (!before.accessibility && after.accessibility)
    }

    /// How long after a Turn On click the "not in the list?" help may show:
    /// time for the system to put VoiceInput in the list first.
    static let addHintDelay: TimeInterval = 3

    /// Whether a card shows "Can't find VoiceInput in the list? Drag this
    /// icon …" with the draggable app icon and Show in Finder: at least
    /// addHintDelay after its first Turn On click in this run, and while the
    /// permission is still off. Only Accessibility: the system request does
    /// not always add VoiceInput to its System Settings list. Microphone is
    /// asked in a prompt.
    /// - clickedAt: the first Turn On click of each permission in this run.
    static func showsAddHint(_ permission: PermissionRelaunch.Permission,
                             clickedAt: [PermissionRelaunch.Permission: Date], now: Date,
                             _ snapshot: PermissionRelaunch.Snapshot) -> Bool {
        guard let clicked = clickedAt[permission], now.timeIntervalSince(clicked) >= addHintDelay else {
            return false
        }
        switch permission {
        case .microphone: return false
        case .accessibility: return !snapshot.accessibility
        }
    }

    enum MicrophoneStatus: Equatable { case granted, notAsked, denied }

    enum MicrophoneButton: Equatable {
        /// Never asked: show the system prompt.
        case request
        /// The system prompt is already up: nothing to do.
        case none
        /// Asked and denied (or restricted): open System Settings.
        case openSettings
    }

    static func microphoneButton(_ status: MicrophoneStatus, requestPending: Bool) -> MicrophoneButton {
        switch status {
        case .notAsked: return requestPending ? .none : .request
        case .granted, .denied: return .openSettings
        }
    }

    /// Origins (bottom-left, screen coordinates) for the Permissions window
    /// above the download window when both are open, so neither covers the
    /// other's buttons. The pair is centered in `visible`; on a screen too
    /// small for both, the download window keeps the bottom edge.
    static func stackedOrigins(visible: CGRect, top: CGSize, bottom: CGSize,
                               gap: CGFloat = 16) -> (top: CGPoint, bottom: CGPoint) {
        // origin/size only: minX and friends need CoreGraphics.
        let height = top.height + gap + bottom.height
        let bottomY = visible.origin.y + max(0, (visible.size.height - height) / 2)
        func x(_ size: CGSize) -> CGFloat {
            visible.origin.x + max(0, (visible.size.width - size.width) / 2)
        }
        return (CGPoint(x: x(top), y: bottomY + bottom.height + gap), CGPoint(x: x(bottom), y: bottomY))
    }
}

/// The start cue of a Right ⌘ press. Recording starts at the press, so no
/// words are lost, and the cue waits a short cueDelay (shorter than tapMax):
/// a press released before then plays nothing, so a quick tap or the first
/// press of a double-tap stays silent. A press released between cueDelay and
/// tapMax is still a tap but has already played the cue; if it turns into a
/// double-tap, the lock cue cuts the start cue off.
enum StartCue {
    /// How long the cue waits: cueDelay after the press. `elapsed` is the
    /// time already gone since the press (a slow audio engine start), so the
    /// cue is not late by it.
    static func delay(cueDelay: TimeInterval, elapsed: TimeInterval = 0) -> TimeInterval {
        max(0, cueDelay - elapsed)
    }

    /// A press released after heldFor is a tap (no stop cue, audio dropped).
    static func isTap(heldFor: TimeInterval, tapMax: TimeInterval) -> Bool { heldFor < tapMax }

    /// When the delay ends: play the cue only if the same press is still
    /// held and has been held for cueDelay. Released by then: no cue.
    static func plays(stillHeld: Bool, heldFor: TimeInterval, cueDelay: TimeInterval) -> Bool {
        stillHeld && heldFor >= cueDelay
    }
}

/// Push-to-talk on Right ⌘, from flagsChanged events. Whether Right ⌘ is
/// down comes from its own device bit (NX_DEVICERCMDKEYMASK, 0x10 in the
/// event's raw flags), not from the Command flag, which either ⌘ sets: with
/// Left ⌘ also held, releasing Right ⌘ leaves the Command flag on.
enum RightCommandHotkey {
    static let keycode: Int64 = 54           // kVK_RightCommand
    static let deviceMask: UInt64 = 0x10     // NX_DEVICERCMDKEYMASK

    enum Edge: Equatable { case press, release }

    static func isDown(flags: UInt64) -> Bool { flags & deviceMask != 0 }

    /// The press or release a flagsChanged event makes, given whether Right
    /// ⌘ was held before it. Other keys' events (Left ⌘ included) change
    /// nothing.
    static func edge(keycode: Int64, flags: UInt64, held: Bool) -> Edge? {
        guard keycode == self.keycode else { return nil }
        let down = isDown(flags: flags)
        if down && !held { return .press }
        if !down && held { return .release }
        return nil
    }
}
