import AppKit
import CoreGraphics
import ApplicationServices

/// Pastes text at the cursor via NSPasteboard + synthetic ⌘V. Posting the
/// keystroke needs Accessibility, granted to this app. Call off the main
/// thread — it sleeps briefly to let the pasteboard and paste settle.
///
/// Two modes:
/// - `paste(_:)` — single-shot (PTT): snapshot clipboard, paste, restore —
///   unless another write replaced ours before the restore (guarded by
///   `changeCount`). Runs on the same serial paste queue as session mode, so
///   pastes never interleave; if it lands mid-session, it keeps the session
///   restore intact.
/// - Session mode (long dictation, R4.1): snapshot once at lock entry,
///   per-segment pastes just set + ⌘V (no restore, short settle), restore once
///   at session end guarded by `changeCount`; if a paste was denied, the full
///   joined text replaces the clipboard instead. Any other clipboard write
///   after ours wins and the restore is skipped. All session calls must run on
///   ONE serial queue (main.swift's paste queue) — the state below is not
///   otherwise synchronized.
enum Paster {
    @discardableResult static func paste(_ text: String) -> Bool {
        let saved = snapshotItems()
        // Mid-session the clipboard may hold our last session write. Putting
        // it back changes changeCount, so record the restored copy as ours too
        // or finishSessionClipboard would skip the end-of-session restore.
        let holdsSessionWrite = lastWriteChangeCount == NSPasteboard.general.changeCount
        setString(text)
        let ourWrite = NSPasteboard.general.changeCount
        guard AXIsProcessTrusted() else { return false }
        usleep(50_000)
        synthesizeCmdV()
        // Give slow apps time to read the pasteboard before it is restored.
        usleep(300_000)
        // Someone else wrote the clipboard meanwhile (the user copied
        // something): theirs wins, nothing is restored. A held session write
        // is then gone too, so the end-of-session restore is skipped as well.
        guard NSPasteboard.general.changeCount == ourWrite else { return true }
        restoreItems(saved)
        if holdsSessionWrite { lastWriteChangeCount = NSPasteboard.general.changeCount }
        return true
    }

    // MARK: - Session mode (serial paste queue only)

    private static var sessionSaved: [[NSPasteboard.PasteboardType: Data]] = []
    private static var lastWriteChangeCount: Int?
    private static var sessionPasteDenied = false

    /// Snapshot the clipboard once for the whole session (lock entry).
    static func sessionSnapshotClipboard() {
        sessionSaved = snapshotItems()
        lastWriteChangeCount = nil
        sessionPasteDenied = false
    }

    /// Set clipboard + ⌘V, no snapshot/restore. The trailing ~120ms sleep keeps
    /// the next clipboard set from stomping a slow app's read of this one
    /// (zero-gap set→⌘V→set pastes the wrong segment in slow apps).
    static func pasteSessionText(_ text: String) {
        setString(text)
        lastWriteChangeCount = NSPasteboard.general.changeCount
        guard AXIsProcessTrusted() else {
            sessionPasteDenied = true
            return
        }
        usleep(50_000)
        synthesizeCmdV()
        usleep(120_000)
    }

    /// Restore the lock-entry snapshot — only if the current changeCount still
    /// equals the one recorded after OUR last write. If we never wrote (no
    /// session paste happened), the clipboard was never touched: skip.
    @discardableResult static func finishSessionClipboard(fullText: String) -> Bool {
        let saved = sessionSaved
        sessionSaved = []
        if sessionPasteDenied {
            sessionPasteDenied = false
            lastWriteChangeCount = nil
            if !fullText.isEmpty { setString(fullText) }
            return !fullText.isEmpty
        }
        guard let last = lastWriteChangeCount else { return false }
        lastWriteChangeCount = nil
        guard NSPasteboard.general.changeCount == last else { return false }
        restoreItems(saved)
        return false
    }

    // MARK: - Shared plumbing

    /// Snapshot every item with all its types (files, images, rich text) so
    /// the restore doesn't flatten the clipboard to plain text.
    private static func snapshotItems() -> [[NSPasteboard.PasteboardType: Data]] {
        (NSPasteboard.general.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
    }

    private static func restoreItems(_ saved: [[NSPasteboard.PasteboardType: Data]]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = saved.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    private static func setString(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func synthesizeCmdV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }
}
