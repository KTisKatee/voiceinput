import AppKit

/// A short message at the top center of the screen, for what the user must
/// not miss (text only copied to the clipboard, a press that cannot record):
/// the menu-bar hint alone is easy to miss.
/// The panel never becomes key or takes focus, lets clicks through, and fades
/// out by itself about 2.5 s later. Main thread only.
final class Toast {
    static let shared = Toast()

    static let visibleTime: TimeInterval = 2.5
    private static let fadeTime: TimeInterval = 0.35

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    /// The message up now; nil once it starts to fade out.
    private(set) var current: String?

    private init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let background = FilledView(fill: PermissionStyle.rgb(0x1d1d1f, alpha: 0.86), radius: 10)
        label.font = .systemFont(ofSize: 13.5, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 18),
            label.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -18),
            label.topAnchor.constraint(equalTo: background.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -10),
        ])
        panel.contentView = background
    }

    var nsPanel: NSPanel { panel }

    /// Show `text` below the menu bar of the screen with the pointer (the
    /// main screen otherwise); a message already up is replaced and its time
    /// starts again.
    func show(_ text: String) {
        hideWork?.cancel()
        current = text
        layout(text)
        // A zero-length animation also stops a fade-out still running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleTime, execute: work)
    }

    /// Size the panel to the text and put it at the top center.
    func layout(_ text: String) {
        label.stringValue = text
        guard let content = panel.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height - 14,
                              width: size.width, height: size.height), display: true)
    }

    private func fadeOut() {
        hideWork = nil
        current = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeTime
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Shown again meanwhile: keep it.
            guard let self, self.hideWork == nil else { return }
            self.panel.orderOut(nil)
        })
    }
}
