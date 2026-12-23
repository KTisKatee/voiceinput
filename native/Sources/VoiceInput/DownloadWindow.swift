import AppKit

/// Small window showing a model download: model name, progress bar and size.
/// Closing it (or "Continue in Background") only hides it; the download goes
/// on and the progress line in the menu brings it back. The app owns the
/// download; this window only reports and forwards the two button actions.
final class DownloadWindow: NSObject, NSWindowDelegate {
    var onCancel: (() -> Void)?
    var onRetry: (() -> Void)?
    /// The window was brought to the front (the app may move it).
    var onShow: (() -> Void)?
    /// The window is gone from the screen, however it was closed.
    var onHide: (() -> Void)?

    private enum State { case downloading, done, failed }
    private var state = State.downloading
    // What the texts are made from, so relabel() can show them again.
    private var model = ""
    private var bytes: (done: Int64, total: Int64) = (0, 0)
    private var failure: (reason: String, retryIn: Int?) = ("", nil)
    private let window: NSWindow
    private let headline = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let primary = NSButton(title: "", target: nil, action: nil)
    private let secondary = NSButton(title: "", target: nil, action: nil)
    private var closeTimer: Timer?
    private let width: CGFloat = 380

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = L10n.text(.downloadWindowTitle)
        window.isReleasedWhenClosed = false
        window.delegate = self

        headline.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        headline.lineBreakMode = .byTruncatingMiddle
        detail.preferredMaxLayoutWidth = width
        detail.textColor = .secondaryLabelColor
        progress.style = .bar
        progress.minValue = 0
        progress.maxValue = 100
        progress.isIndeterminate = true
        for button in [primary, secondary] {
            button.bezelStyle = .rounded
            button.target = self
        }
        primary.keyEquivalent = "\r"
        primary.action = #selector(primaryClicked)
        secondary.action = #selector(secondaryClicked)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [spacer, secondary, primary])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let stack = NSStackView(views: [headline, progress, detail, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: detail)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 18, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            headline.widthAnchor.constraint(equalToConstant: width),
            progress.widthAnchor.constraint(equalToConstant: width),
            detail.widthAnchor.constraint(equalToConstant: width),
            buttons.widthAnchor.constraint(equalToConstant: width),
        ])
    }

    var isVisible: Bool { window.isVisible }

    /// Bring the window to the front. The app is a menu-bar app, so it has
    /// to activate itself first or the window opens behind other apps.
    func show() {
        closeTimer?.invalidate(); closeTimer = nil
        window.title = L10n.text(.downloadWindowTitle)
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible {
            fitToContent()
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        onShow?()
    }

    var nsWindow: NSWindow { window }

    /// Size the window to its content (the failure text can take two lines).
    func fitToContent() {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        window.setContentSize(content.fittingSize)
    }

    func hide() {
        closeTimer?.invalidate(); closeTimer = nil
        window.orderOut(nil)
        onHide?()
    }

    /// total 0 means the size is not known yet.
    func showProgress(model: String, done: Int64, total: Int64) {
        state = .downloading
        self.model = model
        bytes = (done, total)
        closeTimer?.invalidate(); closeTimer = nil
        if total > 0 {
            progress.stopAnimation(nil)
            progress.isIndeterminate = false
            progress.doubleValue = Double(Int(100 * done / total))
        } else {
            progress.isIndeterminate = true
            progress.startAnimation(nil)
        }
        progress.isHidden = false
        relabel()
    }

    /// Downloaded and verified. A visible window says so and closes itself
    /// about 1.5 s later; a hidden one stays hidden.
    func showDone(model: String) {
        state = .done
        self.model = model
        progress.stopAnimation(nil)
        progress.isIndeterminate = false
        progress.doubleValue = 100
        progress.isHidden = false
        relabel()
        closeTimer?.invalidate()
        guard window.isVisible else { return }
        let timer = Timer(timeInterval: 1.5, repeats: false) { [weak self] _ in
            self?.hide()
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    /// retryIn: seconds until the app retries on its own, if it will.
    func showFailed(model: String, reason: String, retryIn: Int?) {
        state = .failed
        self.model = model
        failure = (reason, retryIn)
        closeTimer?.invalidate(); closeTimer = nil
        progress.isHidden = true
        progress.stopAnimation(nil)
        relabel()
    }

    /// Every text and button title of the current state in the current
    /// interface language. Leaves the state, the progress bar and the
    /// close timer alone, so it also follows an Interface Language change.
    /// The failure reason is shown as it was passed in.
    func relabel() {
        window.title = L10n.text(.downloadWindowTitle)
        switch state {
        case .downloading:
            headline.stringValue = L10n.format(.downloadWindowModel, model)
            if bytes.total > 0 {
                detail.stringValue = L10n.format(.downloadWindowProgress,
                                                 Double(bytes.done) / 1_000_000_000,
                                                 Double(bytes.total) / 1_000_000_000,
                                                 Int(100 * bytes.done / bytes.total))
            } else {
                detail.stringValue = L10n.text(.downloadWindowPreparing)
            }
            setButtons(primary: L10n.text(.downloadBackground), secondary: L10n.text(.downloadCancel))
        case .done:
            headline.stringValue = model
            detail.stringValue = L10n.text(.downloadDone)
            setButtons(primary: nil, secondary: nil)
        case .failed:
            headline.stringValue = L10n.format(.downloadWindowModel, model)
            var text = L10n.format(.downloadWindowFailed, failure.reason)
            if let retryIn = failure.retryIn { text += "\n" + L10n.format(.downloadAutoRetry, retryIn) }
            detail.stringValue = text
            setButtons(primary: L10n.text(.downloadRetryButton), secondary: L10n.text(.downloadCancel))
        }
    }

    private func setButtons(primary primaryTitle: String?, secondary secondaryTitle: String?) {
        primary.title = primaryTitle ?? ""
        primary.isHidden = primaryTitle == nil
        secondary.title = secondaryTitle ?? ""
        secondary.isHidden = secondaryTitle == nil
    }

    @objc private func primaryClicked() {
        switch state {
        case .downloading, .done: hide()
        case .failed: onRetry?()
        }
    }

    @objc private func secondaryClicked() {
        hide()
        onCancel?()
    }

    func windowWillClose(_ notification: Notification) {
        closeTimer?.invalidate(); closeTimer = nil
        // Still visible at this point.
        DispatchQueue.main.async { [weak self] in self?.onHide?() }
    }
}
