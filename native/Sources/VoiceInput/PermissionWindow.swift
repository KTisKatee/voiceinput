import AppKit

/// The Permissions window: the app icon and a heading, one card per
/// permission with what it is for and a Turn On button, and a progress bar
/// for the two (both required). Once they are all on, the same page says
/// "Ready to go" (heading and how to use it), both cards show "✓ On", the
/// bar is full and an OK button shows under it; it closes itself about 5 s
/// later, waiting while the pointer is over it (see PermissionGuide.page and
/// DoneClose). The app checks the permissions and feeds every result to
/// update(_:).
final class PermissionWindow: NSObject, NSWindowDelegate {
    typealias Permission = PermissionRelaunch.Permission

    /// A Turn On button was clicked.
    var onTurnOn: ((Permission) -> Void)?
    /// The window was brought to the front or resized (the app may move it).
    var onFrameChange: (() -> Void)?

    static let width: CGFloat = 460
    private static let cardWidth: CGFloat = 420

    private let window: NSWindow
    private let page = NSStackView()
    private let headline = PermissionStyle.label(size: 19, weight: .bold, color: PermissionStyle.ink)
    private let subline = PermissionStyle.label(size: 14, color: PermissionStyle.secondary, wrapping: true)
    private var cards: [Permission: PermissionCard] = [:]
    private let progressBar = GradientProgressBar()
    private let progressLabel = PermissionStyle.label(size: 12.5, color: PermissionStyle.secondary)
    /// The OK button under the progress bar, on the "ready" page only.
    private let doneRow = NSStackView()
    private let okButton = PillButton(title: L10n.text(.permissionDoneButton), target: nil, action: nil)
    private var snapshot = PermissionRelaunch.Snapshot(microphone: true, accessibility: true)
    /// Runs while the "ready" page is up: checks the pointer and closes the
    /// window when its time is up (PermissionGuide.DoneClose).
    private var doneTicker: Timer?
    private var closeDeadline: Date?
    /// The pointer was over the window since the "ready" page showed.
    private var hoveredSinceDone = false
    /// When each permission's Turn On was first clicked in this run (see
    /// PermissionGuide.showsAddHint).
    private var clickedTurnOn: [Permission: Date] = [:]

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        window.title = L10n.text(.permissionWindowTitle)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        // The design has fixed light colors.
        window.appearance = NSAppearance(named: .aqua)
        window.backgroundColor = PermissionStyle.background
        window.isReleasedWhenClosed = false
        window.delegate = self

        buildPage()
        page.translatesAutoresizingMaskIntoConstraints = false
        let root = FilledView(fill: PermissionStyle.background)
        root.addSubview(page)
        window.contentView = root
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            page.topAnchor.constraint(equalTo: root.topAnchor),
            page.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])
        refresh()
    }

    /// Icon, heading, the two cards, the progress footer and (on the
    /// "ready" page) the OK button. The top inset leaves room for the
    /// (transparent) title bar.
    private func buildPage() {
        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        PermissionStyle.pin(icon, width: 64, height: 64)
        headline.alignment = .center
        subline.alignment = .center
        subline.preferredMaxLayoutWidth = Self.width - 56

        let list = NSStackView()
        list.orientation = .vertical
        list.spacing = 10
        for permission in Permission.allCases {
            let card = PermissionCard(permission: permission, width: Self.cardWidth)
            card.onTurnOn = { [weak self] in self?.onTurnOn?(permission) }
            cards[permission] = card
            list.addArrangedSubview(card)
        }

        progressBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let footer = NSStackView(views: [progressBar, progressLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 12
        footer.edgeInsets = NSEdgeInsets(top: 0, left: 24, bottom: 0, right: 24)
        footer.widthAnchor.constraint(equalToConstant: Self.width).isActive = true

        // Right-aligned under the progress label, with the footer's insets.
        okButton.target = self
        okButton.action = #selector(doneClicked)
        okButton.setPrimary(false)
        doneRow.setViews([okButton], in: .trailing)
        doneRow.orientation = .horizontal
        doneRow.alignment = .centerY
        doneRow.edgeInsets = NSEdgeInsets(top: 0, left: 24, bottom: 0, right: 24)
        doneRow.widthAnchor.constraint(equalToConstant: Self.width).isActive = true

        for view in [icon, headline, subline, list, footer, doneRow] as [NSView] { page.addArrangedSubview(view) }
        page.orientation = .vertical
        page.alignment = .centerX
        page.spacing = 0
        page.setCustomSpacing(10, after: icon)
        page.setCustomSpacing(6, after: headline)
        page.setCustomSpacing(18, after: subline)
        page.setCustomSpacing(22, after: list)
        page.setCustomSpacing(14, after: footer)
        page.edgeInsets = NSEdgeInsets(top: 44, left: 0, bottom: 20, right: 0)
    }

    var isVisible: Bool { window.isVisible }
    var nsWindow: NSWindow { window }

    /// Bring the window to the front (the app is a menu-bar app, so it
    /// activates itself first). With both permissions on (opened at
    /// launch to show a permission relaunch worked) it shows "ready" and
    /// closes itself.
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible {
            refresh()
            fitToContent()
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        // Shown even if macOS does not let the app come to the front.
        window.orderFrontRegardless()
        onFrameChange?()
        scheduleCloseIfDone()
    }

    /// The latest permission check. Updates the page whether or not the
    /// window is open.
    func update(_ snapshot: PermissionRelaunch.Snapshot) {
        guard snapshot != self.snapshot else { scheduleCloseIfDone(); return }
        let pageChanged = PermissionGuide.page(snapshot) != PermissionGuide.page(self.snapshot)
        self.snapshot = snapshot
        refresh()
        if window.isVisible {
            // The OK row comes or goes: grow or shrink smoothly.
            fitToContent(animated: pageChanged)
            onFrameChange?()
        }
        scheduleCloseIfDone()
    }

    func hide() {
        stopDoneTicker()
        window.orderOut(nil)
    }

    /// The page again in the current interface language, same permissions
    /// and page; an open window is refitted to the new texts.
    func relabel() {
        refresh()
        guard window.isVisible else { return }
        fitToContent()
        onFrameChange?()
    }

    /// Turn On was clicked (here or in the menu) and the system request
    /// made: PermissionGuide.addHintDelay later, if the permission is still
    /// off, the card shows how to drag VoiceInput into the list.
    func noteTurnOnClicked(_ permission: Permission) {
        guard clickedTurnOn[permission] == nil else { return }
        clickedTurnOn[permission] = Date()
        // A little after the delay, so the check in refresh() is past it.
        DispatchQueue.main.asyncAfter(deadline: .now() + PermissionGuide.addHintDelay + 0.1) { [weak self] in
            guard let self else { return }
            self.refresh()
            if self.window.isVisible {
                self.fitToContent()
                self.onFrameChange?()
            }
        }
    }

    /// The one page for both states: only the heading, the cards, the bar
    /// and the OK row change.
    private func refresh() {
        let isDone = PermissionGuide.page(snapshot) == .done
        // Texts follow an Interface Language change at the next refresh.
        window.title = L10n.text(.permissionWindowTitle)
        okButton.setText(L10n.text(.permissionDoneButton))
        headline.stringValue = L10n.text(isDone ? .permissionDoneTitle : .permissionHeadNeeded)
        subline.attributedStringValue = PermissionStyle.lines(
            L10n.text(isDone ? .permissionDoneBody : .permissionSubNeeded),
            size: 14, color: PermissionStyle.secondary, spacing: 3, alignment: .center)
        let now = Date()
        for permission in Permission.allCases {
            cards[permission]?.relabel()
            cards[permission]?.apply(PermissionGuide.rowStyle(permission, snapshot),
                                     addHint: PermissionGuide.showsAddHint(permission, clickedAt: clickedTurnOn,
                                                                           now: now, snapshot))
        }
        progressBar.fraction = CGFloat(PermissionGuide.progressFraction(snapshot))
        progressLabel.stringValue = L10n.format(.permissionProgress, PermissionGuide.requiredProgress(snapshot),
                                                PermissionGuide.requiredCount)
        doneRow.isHidden = !isDone
        // Return presses OK only while it shows.
        okButton.keyEquivalent = isDone ? "\r" : ""
    }

    /// Size the window to the page; keep the top edge where it is.
    func fitToContent(animated: Bool = false) {
        guard let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        guard size != window.contentRect(forFrameRect: window.frame).size else { return }
        let top = window.frame.maxY
        window.setContentSize(size)
        var frame = window.frame
        frame.origin.y = top - frame.height
        window.setFrame(frame, display: true, animate: animated)
    }

    /// While the window is open on the "ready" page, check the pointer
    /// every 0.2 s: over the window the close waits; otherwise the window
    /// closes 5 s after the page showed, or 2 s after the pointer left it
    /// (PermissionGuide.DoneClose). Stopped when the page goes away. Polled
    /// rather than tracked, so a pointer already over the window when the
    /// page appears counts too.
    private func scheduleCloseIfDone() {
        guard window.isVisible, PermissionGuide.page(snapshot) == .done else {
            stopDoneTicker()
            return
        }
        guard doneTicker == nil else { return }
        hoveredSinceDone = false
        closeDeadline = nil
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.tickDone() }
        RunLoop.main.add(timer, forMode: .common)
        doneTicker = timer
        tickDone()
    }

    private func tickDone() {
        let hovering = NSMouseInRect(NSEvent.mouseLocation, window.frame, false)
        if hovering { hoveredSinceDone = true }
        guard let delay = PermissionGuide.DoneClose.delay(hovering: hovering, hoveredBefore: hoveredSinceDone) else {
            closeDeadline = nil
            return
        }
        let deadline = closeDeadline ?? Date().addingTimeInterval(delay)
        closeDeadline = deadline
        if Date() >= deadline { hide() }
    }

    private func stopDoneTicker() {
        doneTicker?.invalidate(); doneTicker = nil
        closeDeadline = nil
        hoveredSinceDone = false
    }

    @objc private func doneClicked() { hide() }

    func windowWillClose(_ notification: Notification) {
        stopDoneTicker()
    }
}

/// Colors, fonts and small helpers of the Permissions window design.
enum PermissionStyle {
    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    static let background = rgb(0xfbfbfa)
    static let ink = rgb(0x1d1d1f)
    static let secondary = rgb(0x6e6e73)
    static let line = rgb(0xececec)
    static let coral = rgb(0xE8473B)
    static let coralOutline = rgb(0xE8473B, alpha: 0.35)
    static let peach = rgb(0xFF9A62)
    static let coralSoft = rgb(0xfff1ea)
    static let ok = rgb(0x1f9d55)
    static let okSoft = rgb(0xe9f7ef)
    static let secondaryButton = rgb(0xf0eeec)
    static let track = rgb(0xeeeeee)

    static func label(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                      wrapping: Bool = false) -> NSTextField {
        let field = wrapping ? NSTextField(wrappingLabelWithString: "") : NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    /// Text with extra line spacing (the design's line height).
    static func lines(_ text: String, size: CGFloat, color: NSColor, spacing: CGFloat,
                      alignment: NSTextAlignment) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = spacing
        paragraph.alignment = alignment
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size),
                                                              .foregroundColor: color,
                                                              .paragraphStyle: paragraph])
    }

    static func pin(_ view: NSView, width: CGFloat, height: CGFloat) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([view.widthAnchor.constraint(equalToConstant: width),
                                     view.heightAnchor.constraint(equalToConstant: height)])
    }
}

/// A rounded rectangle with a fill and an optional outline, drawn (not a
/// layer property) so it also shows in cacheDisplay snapshots.
class FilledView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var radius: CGFloat { didSet { needsDisplay = true } }
    var outline: NSColor? { didSet { needsDisplay = true } }
    var outlineWidth: CGFloat = 1 { didSet { needsDisplay = true } }

    init(fill: NSColor, radius: CGFloat = 0, outline: NSColor? = nil) {
        self.fill = fill
        self.radius = radius
        self.outline = outline
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        guard let outline else { return }
        let inset = outlineWidth / 2
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                xRadius: max(0, radius - inset), yRadius: max(0, radius - inset))
        path.lineWidth = outlineWidth
        outline.setStroke()
        path.stroke()
    }
}

/// One permission: icon tile, name and what it is for, then "✓ On" or a
/// Turn On button.
/// Below, a few seconds after a Turn On click, "Can't find VoiceInput in the
/// list? Drag …" with the app icon to drag into System Settings and a Show
/// in Finder link (PermissionGuide.showsAddHint).
final class PermissionCard: FilledView {
    var onTurnOn: (() -> Void)?

    private let width: CGFloat
    private let tile = FilledView(fill: PermissionStyle.coralSoft, radius: 10)
    private let symbol = NSImageView()
    private let use = PermissionStyle.label(size: 12.5, color: PermissionStyle.secondary, wrapping: true)
    private let text = NSStackView()
    private let granted = PermissionStyle.label(size: 13, weight: .semibold, color: PermissionStyle.ok)
    private let button = PillButton(title: L10n.text(.permissionOpenButton), target: nil, action: nil)
    private let addHint = NSStackView()
    private var textWidth: NSLayoutConstraint!
    private let name = PermissionStyle.label(size: 14.5, weight: .semibold, color: PermissionStyle.ink)
    private let hintText = PermissionStyle.label(size: 12, color: PermissionStyle.secondary, wrapping: true)
    private let reveal = LinkButton(title: "", target: nil, action: nil)
    private let nameKey: L10n.Key
    private let useKey: L10n.Key

    init(permission: PermissionRelaunch.Permission, width: CGFloat) {
        self.width = width
        let (nameKey, useKey, symbolName): (L10n.Key, L10n.Key, String) = {
            switch permission {
            case .microphone: return (.microphone, .permissionMicrophoneUse, "mic")
            case .accessibility: return (.accessibility, .permissionAccessibilityUse, "cursorarrow")
            }
        }()
        self.nameKey = nameKey
        self.useKey = useKey
        super.init(fill: .white, radius: 12, outline: PermissionStyle.line)

        PermissionStyle.pin(tile, width: 38, height: 38)
        symbol.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        symbol.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(symbol)
        NSLayoutConstraint.activate([
            symbol.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            symbol.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        ])

        relabel()
        text.addArrangedSubview(name)
        text.addArrangedSubview(use)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        textWidth = text.widthAnchor.constraint(equalToConstant: 200)
        textWidth.isActive = true
        // The wrapped text gets exactly the width it was measured for.
        use.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true

        button.target = self
        button.action = #selector(turnOnClicked)

        let row = NSStackView(views: [tile, text, granted, button])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)

        // Lined up with the name and description; hidden until apply().
        let hintIndent: CGFloat = 14 + 38 + 14
        hintText.preferredMaxLayoutWidth = width - hintIndent - 14
        hintText.widthAnchor.constraint(equalToConstant: width - hintIndent - 14).isActive = true
        reveal.target = self
        reveal.action = #selector(showInFinderClicked)
        let dragRow = NSStackView(views: [AppDragTile(), reveal])
        dragRow.orientation = .horizontal
        dragRow.alignment = .centerY
        dragRow.spacing = 14
        dragRow.setHuggingPriority(.required, for: .horizontal)
        addHint.addArrangedSubview(hintText)
        addHint.addArrangedSubview(dragRow)
        addHint.orientation = .vertical
        addHint.alignment = .leading
        addHint.spacing = 8
        addHint.edgeInsets = NSEdgeInsets(top: 0, left: hintIndent, bottom: 12, right: 14)
        addHint.isHidden = true

        let content = NSStackView(views: [row, addHint])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.widthAnchor.constraint(equalToConstant: width),
            widthAnchor.constraint(equalToConstant: width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Every text of the card in the current interface language; before
    /// apply(), which measures the button and the "On" label.
    func relabel() {
        name.stringValue = L10n.text(nameKey)
        use.attributedStringValue = PermissionStyle.lines(L10n.text(useKey), size: 12.5,
                                                          color: PermissionStyle.secondary, spacing: 2,
                                                          alignment: .left)
        granted.stringValue = L10n.text(.permissionAllowed)
        button.setText(L10n.text(.permissionOpenButton))
        hintText.attributedStringValue = PermissionStyle.lines(L10n.text(.permissionAddHint), size: 12,
                                                               color: PermissionStyle.secondary, spacing: 2,
                                                               alignment: .left)
        reveal.setText(L10n.text(.permissionShowInFinder))
    }

    func apply(_ style: PermissionGuide.RowStyle, addHint showsAddHint: Bool) {
        addHint.isHidden = !showsAddHint
        let isGranted = style == .granted
        tile.fill = isGranted ? PermissionStyle.okSoft : PermissionStyle.coralSoft
        symbol.contentTintColor = isGranted ? PermissionStyle.ok : PermissionStyle.coral
        granted.isHidden = !isGranted
        button.isHidden = isGranted
        button.setPrimary(style == .requiredMissing)
        outline = style == .requiredMissing ? PermissionStyle.coralOutline : PermissionStyle.line
        outlineWidth = style == .requiredMissing ? 1.5 : 1
        // The text takes what the tile and the right-hand side leave.
        let trailing = isGranted ? ceil(granted.intrinsicContentSize.width) : button.intrinsicContentSize.width
        let available = width - 14 * 2 - 38 - 14 * 2 - trailing
        textWidth.constant = available
        use.preferredMaxLayoutWidth = available
    }

    @objc private func turnOnClicked() { onTurnOn?() }

    /// The app in Finder, to drag into the list or find after clicking +.
    @objc private func showInFinderClicked() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }
}

/// The app icon and "VoiceInput" on a light tile; dragging it hands System
/// Settings the app bundle's file URL, as dragging the app from Finder does.
/// The first click drags even while System Settings is in front, and it
/// never moves the window.
final class AppDragTile: FilledView, NSDraggingSource {
    private let icon = NSImageView()
    private var mouseDownEvent: NSEvent?

    init() {
        super.init(fill: PermissionStyle.background, radius: 8, outline: PermissionStyle.line)
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        PermissionStyle.pin(icon, width: 36, height: 36)
        let name = PermissionStyle.label(size: 12, color: PermissionStyle.secondary)
        name.stringValue = "VoiceInput"
        let content = NSStackView(views: [icon, name])
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 12)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // As wide as the icon and name, not the hint text above it.
        content.setHuggingPriority(.required, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("VoiceInput")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // The whole tile takes the mouse, not the icon or name inside it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) { mouseDownEvent = event }
    override func mouseUp(with event: NSEvent) { mouseDownEvent = nil }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        mouseDownEvent = nil
        let item = NSPasteboardItem()
        item.setString(Bundle.main.bundleURL.absoluteString, forType: .fileURL)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(convert(icon.bounds, from: icon), contents: icon.image)
        beginDraggingSession(with: [dragging], event: down, source: self)
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }
}

/// Coral text with no background or outline; the pointing-hand cursor and
/// a slightly lighter coral on hover.
final class LinkButton: NSButton {
    private var hovering = false { didSet { updateTitle() } }

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
        updateTitle()
    }

    func setText(_ text: String) {
        guard text != title else { return }
        title = text
        updateTitle()
        invalidateIntrinsicContentSize()
    }

    private func updateTitle() {
        let color = hovering ? (PermissionStyle.coral.blended(withFraction: 0.15, of: .white) ?? PermissionStyle.coral)
            : PermissionStyle.coral
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: color])
    }

    // Drawn by hand so the text starts at the left edge, in line with the
    // hint above it (the button cell would inset it).
    override var intrinsicContentSize: NSSize {
        let size = attributedTitle.size()
        return NSSize(width: ceil(size.width), height: ceil(size.height) + 4)
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = attributedTitle.size()
        attributedTitle.draw(at: NSPoint(x: 0, y: (bounds.height - size.height) / 2))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

/// A flat rounded button: coral with white text, or light gray with dark
/// text. Hover and press only shade the fill; there is never an outline.
final class PillButton: NSButton {
    private var primary = true
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressing = false { didSet { needsDisplay = true } }
    private let font13 = NSFont.systemFont(ofSize: 13, weight: .semibold)

    convenience init(title: String, target: AnyObject?, action: Selector?) {
        self.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryChange)
    }

    func setText(_ text: String) {
        guard text != title else { return }
        title = text
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    func setPrimary(_ primary: Bool) {
        self.primary = primary
        needsDisplay = true
    }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [.font: font13, .foregroundColor: primary ? NSColor.white : PermissionStyle.ink]
    }

    override var intrinsicContentSize: NSSize {
        let size = (title as NSString).size(withAttributes: titleAttributes)
        return NSSize(width: ceil(size.width) + 28, height: ceil(size.height) + 12)
    }

    override func draw(_ dirtyRect: NSRect) {
        var fill = primary ? PermissionStyle.coral : PermissionStyle.secondaryButton
        if pressing {
            fill = fill.blended(withFraction: 0.12, of: .black) ?? fill
        } else if hovering {
            fill = primary ? (fill.blended(withFraction: 0.1, of: .white) ?? fill)
                : (fill.blended(withFraction: 0.04, of: .black) ?? fill)
        }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        let text = title as NSString
        let size = text.size(withAttributes: titleAttributes)
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2),
                  withAttributes: titleAttributes)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        pressing = true
        // Tracks the mouse until it is released and sends the action.
        super.mouseDown(with: event)
        pressing = false
    }
}

/// The 6 pt progress bar: gray track, peach-to-coral fill.
final class GradientProgressBar: NSView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3)
        PermissionStyle.track.setFill()
        track.fill()
        let filled = bounds.width * min(1, max(0, fraction))
        guard filled > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        let rect = NSRect(x: bounds.minX, y: bounds.minY, width: filled, height: bounds.height)
        NSGradient(starting: PermissionStyle.peach, ending: PermissionStyle.coral)?.draw(in: rect, angle: 0)
        NSGraphicsContext.restoreGraphicsState()
    }
}
