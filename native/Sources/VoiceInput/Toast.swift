import AppKit

/// A short message at the top center of the screen, for what the user must
/// not miss (text only copied to the clipboard, a press that cannot record):
/// the menu-bar hint alone is easy to miss.
/// The panel never becomes key or takes focus and lets clicks through. A shown
/// message fades out by itself about 2.5 s later; a held one stays until it is
/// released (ToastQueue decides what is up). Main thread only.
final class Toast {
    static let shared = Toast()

    private static let fadeTime: TimeInterval = 0.35

    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private lazy var presenter = ToastPresenter { [weak self] text in
        if let text { self?.display(text) } else { self?.fadeOut() }
    }
    /// The message up now; nil once it starts to fade out.
    var current: String? { presenter.current }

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

    /// Show `text` for about 2.5 s; it replaces a message already up.
    func show(_ text: String) { presenter.show(text) }

    /// Keep `text` up until `release`. Other messages cover it meanwhile.
    func hold(_ text: String) { presenter.hold(text) }

    /// Take the held message away; atOnce: even if it only just came up.
    func release(atOnce: Bool) { presenter.release(atOnce: atOnce) }

    /// Show `text` once the messages up now have had their time. It goes
    /// away when a recording starts (makeWay).
    func announce(_ text: String) { presenter.announce(text) }

    /// A recording starts: take an announcement away.
    func makeWay() { presenter.makeWay() }

    /// Let the held message answer a press; false if there is none.
    func answerWithHeld() -> Bool { presenter.answerWithHeld() }

    /// The app is quitting: nothing stays on screen.
    func close() {
        presenter.clear()
        panel.orderOut(nil)
    }

    /// Put `text` up below the menu bar of the screen with the pointer (the
    /// main screen otherwise).
    private func display(_ text: String) {
        layout(text)
        // A zero-length animation also stops a fade-out still running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()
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
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = Self.fadeTime
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Shown again meanwhile: keep it.
            guard let self, self.current == nil else { return }
            self.panel.orderOut(nil)
        })
    }
}
