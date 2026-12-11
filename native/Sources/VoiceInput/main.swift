import AppKit
import AVFoundation
import ApplicationServices
import CoreGraphics
import ServiceManagement

// Menu-bar shell and TCC identity: it owns the mic (Recorder), the hotkey
// (Hotkey), and the paste (Paster), so permissions read "VoiceInput". The Python
// daemon only does MLX inference and requests nothing.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var historyMenu: NSMenu!
    private var micMenu: NSMenu!
    private var modelMenu: NSMenu?
    private var langItem: NSMenuItem!
    private var readyItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    // Relabeled when the Interface Language changes (relabelMenu).
    private var interfaceLanguageMenu: NSMenu!
    private var interfaceLanguageRoot: NSMenuItem!
    private var micRoot: NSMenuItem!
    private var modelRoot: NSMenuItem?
    private var historyRoot: NSMenuItem!
    private var quitItem: NSMenuItem!
    // The first menu line, kept as a recipe so an Interface Language change
    // can show it again in the new language.
    private var statusText: () -> String = { L10n.text(.loading) }
    private var displayedStatus: String { statusText() }
    private var missingPermissions: [L10n.Key] = []
    private var permissionTimer: Timer?
    private var microphoneRequestPending = false
    // When the system Accessibility request was made in this run
    // (PermissionGuide.requestAction).
    private var accessibilityPromptedAt: Date?
    // The first failed hotkey tap attempt with Accessibility on, in the
    // current run of failures (PermissionRelaunch.hotkeyStuck).
    private var tapFailingSince: Date?
    // The permission lines the menu shows now; rebuilt only when it changes.
    private var permissionMenuState: PermissionGuide.MenuState?
    private var tapNeedsRestart = false
    private var daemonHasExited = false
    // Exit status for the menu title, put back after a session it interrupted.
    private var daemonExitStatus: Int32 = 0
    private var retryTimer: Timer?
    private var retryDeadline: Date?
    private var retryAttempt = 0
    private var downloadSpaceError = false
    private var downloadContext: (URL, String, DaemonResources)?
    private var modelDownloaders: [String: ModelDownloader] = [:]
    private var activeDownloader: ModelDownloader?
    // Bumped on every model check or switch. A check or download whose
    // generation is stale when it finishes must not start a daemon.
    private var modelGeneration = 0
    // A model switch stopped the running download and waits for it to end
    // before loading the selected model (ModelSwitch.cancelDownloadThenLoad).
    private var switchWaitingForDownload = false
    // Latest progress of the running download (done, total bytes).
    private var downloadProgress: (Int64, Int64) = (0, 0)
    // Menu line for a download of a model that is not the selected one.
    private var backgroundDownloadItem: NSMenuItem?
    // How the last download of a model that is not the selected one ended
    // without a model (cancelled or failed); the menu line offers to go on.
    private var backgroundStop: BackgroundDownload.Stop?
    // The user pressed "Cancel Download"; the menu line resumes it.
    private var downloadCancelled = false
    // Why the last download failed, shown in the download window.
    private var downloadFailureReason: String?
    // A permission relaunch found the download window hidden: the resumed
    // download in this instance does not pop it up again.
    private var hideNextDownloadWindow = CommandLine.arguments.contains(PermissionRelaunch.hideDownloadWindowArgument)
    private lazy var downloadWindow: DownloadWindow = {
        let window = DownloadWindow()
        window.onCancel = { [weak self] in self?.cancelDownloadByUser() }
        window.onRetry = { [weak self] in self?.retryModelDownload(automatic: false) }
        window.onShow = { [weak self] in self?.arrangeWindows() }
        return window
    }()
    // Opens at launch while either of the two permissions is missing (see
    // PermissionGuide); the permission lines in the menu open it again.
    private lazy var permissionWindow: PermissionWindow = {
        let window = PermissionWindow()
        window.onTurnOn = { [weak self] in self?.turnOnPermission($0) }
        window.onFrameChange = { [weak self] in self?.arrangeWindows() }
        return window
    }()
    // Permission relaunch (see PermissionRelaunch in StartupPolicy.swift).
    private let permissionsTriedBefore = PermissionRelaunch.triedBefore(in: CommandLine.arguments)
    private var relaunching = false
    // A model load was skipped because a relaunch is stopping the daemons;
    // done after all if the relaunch fails.
    private var loadAfterFailedRelaunch = false
    private var permissionsChecked = false
    private var permissionProbeRunning = false
    private var permissionTicks = 0
    // Ask the child process every tick until then, every 10th tick after.
    private var fastProbeUntil = Date().addingTimeInterval(5 * 60)
    // The build's default model (Info.plist VIModelName).
    private var buildDefaultModel: String {
        if let bundled = Bundle.main.object(forInfoDictionaryKey: "VIModelName") as? String,
           ModelChoice.all.contains(bundled) { return bundled }
        return ModelChoice.fallback
    }
    // The model chosen in the Speech Model menu, kept in UserDefaults.
    // Falls back to the build's default.
    private lazy var selectedModel: String = {
        if let saved = UserDefaults.standard.string(forKey: ModelChoice.defaultsKey),
           ModelChoice.all.contains(saved) { return saved }
        return buildDefaultModel
    }()

    private var daemon = Daemon()
    // Daemons replaced by a model switch, kept alive until their process exits.
    private var retiredDaemons: [Daemon] = []
    private let recorder = Recorder()
    private let hotkey = Hotkey()

    private let languages = ["zh", "en", "sv"]
    private var langLabels: [String: String] {
        ["zh": L10n.text(.transcriptionChinese),
         "en": L10n.text(.transcriptionEnglish),
         "sv": L10n.text(.transcriptionSwedish)]
    }
    private var language = "zh"
    private let minDuration = 0.3
    private var ready = false
    private var downloadingModel = false

    // Long-dictation tuning — every threshold in one place (spec: Thresholds).
    private enum Tuning {
        static let tapMax = 0.35            // wall-clock press < this = tap
        static let startCueDelay = 0.15     // start cue if still held this long
        static let doubleTapWindow = 0.4    // second press within this of tap end
        static let sessionTimeout: TimeInterval = 30 * 60
        static let finalizePerSegment: TimeInterval = 30
        static let finalizeCap: TimeInterval = 120
        static let abortDebounce: TimeInterval = 1.0
        // A mic start not answered by then fails the press (MicStart).
        static let micStartTimeout: TimeInterval = 2.0
    }

    private enum Mode {
        case idle
        case ptt(pressedAt: Date)
        // The second press of a double-tap came while the engine was still
        // starting: long dictation begins when the start answers.
        case lockStarting
        case locked
        case finalizing(startedAt: Date)
    }
    private var mode: Mode = .idle
    private var lastTapEnd: Date?
    private var suppressNextRelease = false
    private var graceTimer: Timer?
    // The capture engine's state; its work runs on Recorder's audio queue.
    private var micEngine = MicStart()
    // Fires if the latest mic start takes longer than Tuning.micStartTimeout.
    private var micWatchdog: Timer?
    // The same for each stop that takes a recording, by MicStart token.
    private var micStopWatchdogs: [Int: Timer] = [:]
    // The stop taking the trailing segment of the session being finalized;
    // the session waits for it before it can finish.
    private var trailingStop: Int?
    // The start cue of a push-to-talk press, played startCueDelay after the
    // press if it is still held (StartCue).
    private var startCueTimer: Timer?
    private var sessionTimer: Timer?
    private var finalizeTimer: Timer?
    private var configObserver: NSObjectProtocol?
    private let enterTap = EnterTap()

    // Segment pipeline bookkeeping (all mutated on the main queue).
    private var nextSegmentId = 1
    private var sentOrder: [Int] = []
    private var pendingIds = Set<Int>()
    private var segmentTexts: [Int: String] = [:]
    private var segmentWavs: [Int: String] = [:]

    // Live-paste session state (R4/R4.1). All mutated on the main queue; the
    // paste queue only does clipboard + CGEvent work, in enqueue (= segment)
    // order. Known limitations (spec, stated honestly): the focus guard is
    // app-level (PID), not window/tab-level, and the incremental join assumes
    // the insertion point didn't move between pastes — History is the recovery.
    // Push-to-talk pastes (handleText) go through the same queue, so two
    // results never interleave their clipboard writes and ⌘V.
    private let pasteQueue = DispatchQueue(label: "voiceinput.paste")
    private var sessionTargetPID: pid_t?
    private var lastPastedScalar: Unicode.Scalar?
    private var backlog: [String] = []
    private var activationObserver: NSObjectProtocol?

    private var isSessionActive: Bool {
        switch mode {
        case .locked, .finalizing: return true
        case .idle, .ptt, .lockStarting: return false
        }
    }

    // Only development Info.plist contains this key. The shipped binary has
    // no author-specific path.
    private var projectDir: String {
        Bundle.main.object(forInfoDictionaryKey: "VIProjectDir") as? String ?? ""
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started by a relaunch: wait until the old instance has quit, so
        // two copies never hold the hotkey (or the daemon) at once.
        if let pid = PermissionRelaunch.waitPID(in: CommandLine.arguments) {
            waitForPreviousInstance(pid, deadline: Date().addingTimeInterval(10))
        } else {
            startUp()
        }
    }

    private func waitForPreviousInstance(_ pid: Int32, deadline: Date) {
        guard PTTRecordings.processIsAlive(pid), Date() < deadline else { startUp(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.waitForPreviousInstance(pid, deadline: deadline)
        }
    }

    private func startUp() {
        // Push-to-talk WAVs of an earlier run that ended before its answers came.
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        DispatchQueue.global(qos: .utility).async { PTTRecordings.removeStale(in: temporary) }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("working")

        let menu = NSMenu()
        readyItem = NSMenuItem(title: L10n.text(.loading), action: nil, keyEquivalent: "")
        menu.addItem(readyItem)
        let background = NSMenuItem(title: "", action: #selector(backgroundLineClicked), keyEquivalent: "")
        background.target = self
        background.isHidden = true
        menu.addItem(background)
        backgroundDownloadItem = background
        langItem = NSMenuItem(title: langTitle(), action: #selector(toggleLang), keyEquivalent: "")
        langItem.target = self
        menu.addItem(langItem)
        interfaceLanguageRoot = NSMenuItem(title: L10n.text(.interfaceLanguageMenu), action: nil, keyEquivalent: "")
        interfaceLanguageMenu = NSMenu()
        interfaceLanguageRoot.submenu = interfaceLanguageMenu
        menu.addItem(interfaceLanguageRoot)
        buildInterfaceLanguageMenu()
        micRoot = NSMenuItem(title: L10n.text(.micMenu), action: nil, keyEquivalent: "")
        micMenu = NSMenu()
        micRoot.submenu = micMenu
        micMenu.delegate = self
        menu.addItem(micRoot)
        buildMicMenu()
        refreshMicDevices()
        // Model choice only applies to the standalone app, which manages its
        // own model files. The development build uses the checkout's models/.
        let standalone = DaemonResources.resolve(resourcePath: Bundle.main.resourcePath, projectDir: projectDir).appDirectory != nil
        if standalone {
            let modelRoot = NSMenuItem(title: L10n.text(.modelMenu), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            modelRoot.submenu = submenu
            submenu.delegate = self
            modelMenu = submenu
            self.modelRoot = modelRoot
            menu.addItem(modelRoot)
            buildModelMenu()
        }
        historyRoot = NSMenuItem(title: L10n.text(.history), action: nil, keyEquivalent: "")
        historyMenu = NSMenu()
        historyRoot.submenu = historyMenu
        menu.addItem(historyRoot)
        refreshHistory(History.load())
        loginItem = NSMenuItem(title: L10n.text(.loginItem), action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(.separator())
        quitItem = NSMenuItem(title: L10n.text(.quit), action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem.menu = menu
        menu.delegate = self

        wireDaemon(daemon)
        // A fresh install picks its model before anything is downloaded.
        let askModel = standalone && chooseStartupModel()
        if !askModel { prepareDaemon() }

        hotkey.onPress = { [weak self] in self?.handlePress() }
        hotkey.onRelease = { [weak self] in self?.handleRelease() }
        hotkey.onLanguageToggle = { [weak self] in self?.toggleLang() }
        runFirstLaunchDialog(askModel: askModel)
        if askModel { prepareDaemon() } else if standalone { resumeBackgroundDownloadAfterRelaunch() }
        checkPermissions()
        // After the model choice (above): a missing permission (either of
        // the two) opens the Permissions window; after a permission relaunch
        // with both there, it shows "ready" and closes itself.
        switch PermissionGuide.atLaunch(permissionSnapshot, relaunchedForPermissions: !permissionsTriedBefore.isEmpty) {
        case .show, .showAllSet: permissionWindow.show()
        case .none: break
        }
        // Relaunched because a permission was granted: say it took effect.
        let nowGranted = permissionsTriedBefore.allSatisfy {
            PermissionRelaunch.relaunchWorked($0, permissionSnapshot, hotkeyListening: hotkey.isListening)
        }
        if !permissionsTriedBefore.isEmpty && nowGranted {
            flashStatusText(L10n.text(.permissionsActive), duration: 2.5)
        }
    }

    /// Permissions as this process sees them (the last checkPermissions).
    private var permissionSnapshot: PermissionRelaunch.Snapshot {
        PermissionRelaunch.Snapshot(microphone: !missingPermissions.contains(.microphone),
                                    accessibility: !missingPermissions.contains(.accessibility))
    }

    /// With both the Permissions and the download window open, put the
    /// Permissions window above the download window so neither hides the
    /// other's buttons.
    private func arrangeWindows() {
        guard permissionWindow.isVisible, downloadWindow.isVisible else { return }
        let top = permissionWindow.nsWindow
        let bottom = downloadWindow.nsWindow
        guard let screen = top.screen ?? NSScreen.main else { return }
        let origins = PermissionGuide.stackedOrigins(visible: screen.visibleFrame,
                                                     top: top.frame.size, bottom: bottom.frame.size)
        top.setFrameOrigin(origins.top)
        bottom.setFrameOrigin(origins.bottom)
    }

    /// Settles the model to use at launch (StartupModel.decide). Returns true
    /// when the user has to choose: no choice saved and no model on this Mac.
    /// A model already on this Mac is used and saved, never downloaded again.
    private func chooseStartupModel() -> Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        let onDisk = ModelChoice.all.filter { name in
            // A full build's own model counts even if incomplete:
            // prepareDaemon reports that instead of downloading.
            let bundled = resources.appendingPathComponent("models/\(name)", isDirectory: true)
            if FileManager.default.fileExists(atPath: bundled.path) { return true }
            guard let manifest = try? ModelLocator.bundledManifest(resources: resources, name: name) else { return false }
            return ModelLocator.existing(resources: resources, manifest: manifest) != nil
        }
        let decision = StartupModel.decide(saved: UserDefaults.standard.string(forKey: ModelChoice.defaultsKey),
                                           onDisk: onDisk, buildDefault: buildDefaultModel,
                                           choices: ModelChoice.all)
        switch decision {
        case .ask:
            return true
        case .use(let name, let remember):
            selectedModel = name
            if remember { UserDefaults.standard.set(name, forKey: ModelChoice.defaultsKey) }
            buildModelMenu()
            return false
        }
    }

    /// A permission relaunch found a download running in the background:
    /// go on with it here, window closed, while the selected model loads.
    private func resumeBackgroundDownloadAfterRelaunch() {
        guard let name = PermissionRelaunch.backgroundDownload(in: CommandLine.arguments, choices: ModelChoice.all),
              name != selectedModel, !downloadingModel,
              let resources = Bundle.main.resourceURL,
              !FileManager.default.fileExists(atPath: resources.appendingPathComponent("models/\(name)").path),
              let manifest = try? ModelLocator.bundledManifest(resources: resources, name: name),
              ModelLocator.existing(resources: resources, manifest: manifest) == nil else { return }
        let base = DaemonResources.resolve(resourcePath: Bundle.main.resourcePath, projectDir: projectDir)
        startModelDownload(resources: resources, name: name, base: base, showWindow: false)
    }

    /// First launch: the welcome text and, on a fresh install, the model
    /// choice share one alert, so the user never faces two at once. Nothing
    /// is downloaded until a model button is clicked. No system permission
    /// prompt comes up by itself: the Permissions window asks for a click.
    private func runFirstLaunchDialog(askModel: Bool) {
        let showWelcome = !UserDefaults.standard.bool(forKey: "VIFirstLaunchGuideShown")
        guard showWelcome || askModel else { return }
        UserDefaults.standard.set(true, forKey: "VIFirstLaunchGuideShown")
        let alert = NSAlert()
        alert.messageText = L10n.text(showWelcome ? .welcomeTitle : .modelChoiceTitle)
        alert.informativeText = ([showWelcome ? L10n.text(.welcomeBody) : nil,
                                  askModel ? L10n.text(.modelChoiceBody) : nil] as [String?])
            .compactMap { $0 }.joined(separator: "\n\n")
        // 0.6B is the first, highlighted button (Return picks it), 1.7B the
        // second. There is no cancel: a model must be chosen.
        let choices = askModel ? ModelChoice.all : []
        let resources = Bundle.main.resourceURL
        for name in choices {
            let manifest = resources.flatMap { try? ModelLocator.bundledManifest(resources: $0, name: name) }
            alert.addButton(withTitle: modelTitle(name, manifest: manifest))
        }
        if choices.isEmpty { alert.addButton(withTitle: L10n.text(.welcomeButton)) }
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard choices.indices.contains(index) else { return }
        selectedModel = choices[index]
        UserDefaults.standard.set(selectedModel, forKey: ModelChoice.defaultsKey)
        buildModelMenu()
    }

    private func wireDaemon(_ target: Daemon) {
        target.onReady = { [weak self] in
            self?.ready = true
            self?.daemonHasExited = false
            self?.setStatus(.ready)
            self?.refreshPermissionMenu()
        }
        target.onText = { [weak self] text in self?.handleText(text) }
        target.onSegment = { [weak self] id, text in
            guard let self else { return }
            self.pendingIds.remove(id)
            if let text = text {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.segmentTexts[id] = trimmed
                // Live paste (R4): the daemon is serial, so arrival order ==
                // segment order; error segments (text == nil) are skipped.
                if !trimmed.isEmpty, self.isSessionActive {
                    self.deliverSegmentText(trimmed)
                }
            }
            if let wav = self.segmentWavs.removeValue(forKey: id) {
                try? FileManager.default.removeItem(atPath: wav)
            }
            if case .finalizing = self.mode, self.pendingIds.isEmpty, self.trailingStop == nil {
                self.finishFinalize(reason: nil)
            }
        }
        target.onError = { [weak self] error in
            NSLog("VoiceInput daemon error: %@", error)
            if self?.ready == false {
                self?.setStatus(.daemonError)
            }
            // A failed push-to-talk request: leave the "working" icon.
            self?.showIdleIconIfIdle()
        }
        target.onExit = { [weak self] status in
            NSLog("VoiceInput: daemon exited with status %d", status)
            self?.ready = false
            self?.daemonHasExited = true
            self?.daemonExitStatus = status
            self?.setStatusText(L10n.format(.daemonExited, status))
            self?.refreshPermissionMenu()
            if case .locked = self?.mode {
                self?.beginFinalize(byEnter: false)
            }
            if case .finalizing = self?.mode {
                self?.finishFinalize(reason: "daemon exited")
            }
        }
    }

    private func prepareDaemon() {
        // The new instance loads the model; see relaunch.
        if relaunching { loadAfterFailedRelaunch = true; return }
        let base = DaemonResources.resolve(resourcePath: Bundle.main.resourcePath, projectDir: projectDir)
        guard base.appDirectory != nil,
              let resources = Bundle.main.resourceURL else {
            daemon.start(resources: base)  // development build
            return
        }
        modelGeneration += 1
        let generation = modelGeneration
        let name = selectedModel
        guard let manifest = try? ModelLocator.bundledManifest(resources: resources, name: name) else {
            setStatus(.manifestError)
            setIcon("error")
            return
        }
        setStatus(.checking)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bundled = resources.appendingPathComponent("models/\(name)", isDirectory: true)
            let bundledExists = FileManager.default.fileExists(atPath: bundled.path)
            let model = bundledExists
                ? (ModelLocator.isComplete(bundled, manifest: manifest) ? bundled : nil)
                : ModelLocator.existing(resources: resources, manifest: manifest)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.modelGeneration == generation else { return }
                if let model {
                    self.daemon.start(resources: base.usingModel(model))
                } else if bundledExists {
                    // A bundled model means this is full; never download in full.
                    self.setStatus(.bundledIncomplete)
                    self.setIcon("error")
                } else if self.downloadingModel {
                    // A download of the other model is still running (the
                    // selected one was on disk at the switch but is not now):
                    // stop it; this runs again when it has stopped.
                    self.switchWaitingForDownload = true
                    self.activeDownloader?.cancel()
                    self.refreshBackgroundDownloadItem()
                } else {
                    let show = !self.hideNextDownloadWindow
                    self.hideNextDownloadWindow = false
                    self.startModelDownload(resources: resources, name: name, base: base, showWindow: show)
                }
            }
        }
    }

    /// showWindow brings the download window to the front; otherwise it is
    /// only updated (an automatic retry must not pop it up every time).
    /// The download may end up in the background: the user can switch to a
    /// model already on this Mac while it runs (see ModelSwitch).
    private func startModelDownload(resources: URL, name: String, base: DaemonResources, showWindow: Bool) {
        guard !downloadingModel else { return }
        downloadSpaceError = false
        downloadCancelled = false
        downloadFailureReason = nil
        backgroundStop = nil
        retryTimer?.invalidate(); retryTimer = nil
        retryDeadline = nil
        downloadContext = (resources, name, base)
        let downloader = modelDownloaders[name] ?? ModelDownloader(resources: resources, modelName: name)
        modelDownloaders[name] = downloader
        downloader.resetCancel()
        activeDownloader = downloader
        downloadingModel = true
        downloadProgress = (0, 0)
        let display = Self.modelDisplayName(name)
        downloadWindow.showProgress(model: display, done: 0, total: 0)
        if showWindow { downloadWindow.show() }
        if name == selectedModel { setStatusText(L10n.format(.downloading, 0, 0.0, 0.0)) }
        refreshBackgroundDownloadItem()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Downloading VoiceInput model")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let result: Result<URL, Error>
            do {
                result = .success(try downloader.download { done, total in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.activeDownloader === downloader, !downloader.isCancelled else { return }
                        self.downloadProgress = (done, total)
                        if name == self.selectedModel { self.setStatusText(self.downloadStatusText()) }
                        self.refreshBackgroundDownloadItem()
                        self.downloadWindow.showProgress(model: display, done: done, total: total)
                    }
                })
            } catch {
                if case DownloadError.cancelled = error {} else {
                    NSLog("VoiceInput model download failed: %@", error.localizedDescription)
                }
                result = .failure(error)
            }
            DispatchQueue.main.async { [weak self] in
                // Cancelled while the last file was checked and moved into
                // place: the user asked to stop, so do not load this model.
                var outcome = result
                if case .success = result, downloader.isCancelled { outcome = .failure(DownloadError.cancelled) }
                self?.downloadFinished(name: name, base: base, result: outcome)
            }
        }
    }

    /// The running download ended (downloaded and verified, failed or
    /// cancelled). ModelSwitch.finish decides what it means now.
    private func downloadFinished(name: String, base: DaemonResources, result: Result<URL, Error>) {
        downloadingModel = false
        activeDownloader = nil
        let waiting = switchWaitingForDownload
        switchWaitingForDownload = false
        refreshBackgroundDownloadItem()
        let display = Self.modelDisplayName(name)
        var cancelled = false
        if case .failure(let error) = result, case DownloadError.cancelled = error { cancelled = true }
        switch ModelSwitch.finish(model: name, selected: selectedModel, switchWaiting: waiting) {
        case .loadSelected:
            // Keep the files; load whatever is selected now.
            backgroundStop = nil
            prepareDaemon()
        case .keepInBackground:
            // The user's choice stays. A finished model is only marked
            // downloaded, so switching to it later is instant.
            switch result {
            case .success:
                buildModelMenu()
                downloadWindow.showDone(model: display)
                flashStatusText(L10n.format(.backgroundDownloaded, Self.modelSizeName(name)), duration: 4)
            case .failure(let error):
                // The menu line stays, to resume or to reopen the window.
                if cancelled {
                    backgroundStop = .paused
                    downloadWindow.hide()
                } else {
                    backgroundStop = .failed
                    downloadFailureReason = Self.failureReason(error)
                    downloadWindow.showFailed(model: display, reason: downloadFailureReason ?? "", retryIn: nil)
                }
                refreshBackgroundDownloadItem()
            }
        case .useDownloaded:
            switch result {
            case .success(let model):
                downloadCancelled = false
                retryAttempt = 0
                downloadWindow.showDone(model: display)
                // The new instance loads the model; see relaunch.
                if relaunching { loadAfterFailedRelaunch = true; return }
                setStatus(.loading)
                daemon.start(resources: base.usingModel(model))
            case .failure(let error):
                if cancelled || downloadCancelled {
                    // "Cancel Download": partial files stay; the menu line
                    // resumes the download.
                    downloadCancelled = true
                    downloadWindow.hide()
                    setStatus(.downloadCancelled)
                    return
                }
                downloadFailureReason = Self.failureReason(error)
                if isDiskSpaceFailure(error) {
                    downloadSpaceError = true
                    if case DownloadError.insufficientSpace(let bytes) = error, bytes > 0 {
                        setStatusText(L10n.format(.diskSpace, Double(bytes) / 1_000_000_000))
                    } else {
                        setStatus(.diskFull)
                    }
                    downloadWindow.showFailed(model: display, reason: downloadFailureReason ?? "", retryIn: nil)
                } else {
                    downloadSpaceError = false
                    scheduleDownloadRetry()
                }
                updateDisplayedStatus()
            }
        }
    }

    /// Text for the download window: disk space in GB, otherwise the error.
    private static func failureReason(_ error: Error) -> String {
        guard isDiskSpaceFailure(error) else { return error.localizedDescription }
        if case DownloadError.insufficientSpace(let bytes) = error, bytes > 0 {
            return L10n.format(.diskSpaceShort, Double(bytes) / 1_000_000_000)
        }
        return L10n.text(.diskFullShort)
    }

    private func downloadStatusText() -> String {
        let (done, total) = downloadProgress
        let percent = total > 0 ? Int(100 * done / total) : 0
        return L10n.format(.downloading, percent, Double(done) / 1_000_000_000, Double(total) / 1_000_000_000)
    }

    private var downloadPercent: Int {
        downloadProgress.1 > 0 ? Int(100 * downloadProgress.0 / downloadProgress.1) : 0
    }

    /// A download for the selected model (the first menu line shows it).
    private var foregroundDownloading: Bool {
        downloadingModel && downloadContext?.1 == selectedModel
    }

    /// The menu line of a download for a model that is not the selected one.
    private var backgroundLine: BackgroundDownload.Line {
        BackgroundDownload.line(model: downloadContext?.1, selected: selectedModel, running: downloadingModel,
                                stopping: switchWaitingForDownload || activeDownloader?.isCancelled != false,
                                stopped: backgroundStop)
    }

    /// Show, update or hide the menu line of a background download.
    private func refreshBackgroundDownloadItem() {
        let line = backgroundLine
        if let name = downloadContext?.1 {
            let display = Self.modelDisplayName(name)
            switch line {
            case .downloading:
                backgroundDownloadItem?.title = L10n.format(.backgroundDownloading, display, downloadPercent)
            case .paused:
                backgroundDownloadItem?.title = L10n.format(.backgroundPaused, display)
            case .failed:
                backgroundDownloadItem?.title = L10n.format(.backgroundFailed, display)
            case .hidden:
                break
            }
        }
        backgroundDownloadItem?.isHidden = line == .hidden
    }

    /// Running: reopen the window. Paused: go on downloading. Failed: the
    /// window with the reason and Retry. The selected model is not touched.
    @objc private func backgroundLineClicked() {
        switch backgroundLine {
        case .downloading:
            downloadWindow.show()
        case .paused:
            retryModelDownload(automatic: false)
        case .failed:
            if let context = downloadContext {
                downloadWindow.showFailed(model: Self.modelDisplayName(context.1),
                                          reason: downloadFailureReason ?? "", retryIn: nil)
            }
            downloadWindow.show()
        case .hidden:
            break
        }
    }

    /// "1.7B" for the menu-bar flash.
    private static func modelSizeName(_ name: String) -> String {
        name.contains("0.6B") ? "0.6B" : "1.7B"
    }

    /// "Qwen3-ASR 1.7B" for the download window.
    private static func modelDisplayName(_ name: String) -> String {
        name.contains("0.6B") ? "Qwen3-ASR 0.6B" : "Qwen3-ASR 1.7B"
    }

    /// The first menu line: while downloading it reopens the download window;
    /// after a failure or a cancel it starts the download again.
    @objc private func statusLineClicked() {
        if downloadingModel {
            if foregroundDownloading, !downloadCancelled, !switchWaitingForDownload { downloadWindow.show() }
            return
        }
        retryModelDownload(automatic: false)
    }

    /// automatic: the retry timer ran out. Then the window is only updated;
    /// a retry the user asked for brings it to the front.
    /// A failed background download (another model is selected) is retried
    /// in the background from its window.
    private func retryModelDownload(automatic: Bool) {
        guard !downloadingModel, let context = downloadContext else { return }
        if context.1 == selectedModel {
            retryTimer?.invalidate(); retryTimer = nil
            retryDeadline = nil
        } else if automatic {
            return
        }
        startModelDownload(resources: context.0, name: context.1, base: context.2, showWindow: !automatic)
    }

    /// "Cancel Download" in the window: same as the cancel of a model switch
    /// (the partial files stay and resume later), but nothing new starts.
    private func cancelDownloadByUser() {
        guard let context = downloadContext else { return }
        if context.1 != selectedModel {
            // A background download: just stop it, the selected model runs on.
            // A failed one that is not running is only marked paused.
            downloadFailureReason = nil
            if downloadingModel { activeDownloader?.cancel() } else { backgroundStop = .paused }
            refreshBackgroundDownloadItem()
            return
        }
        retryTimer?.invalidate(); retryTimer = nil
        retryDeadline = nil
        downloadSpaceError = false
        downloadFailureReason = nil
        downloadCancelled = true
        activeDownloader?.cancel()
        setStatus(.downloadCancelled)
    }

    // Speech Model submenu: both Qwen3-ASR sizes with their download size.
    // Rebuilt each time it opens so "download needed" stays current.
    private func buildModelMenu() {
        guard let modelMenu, let resources = Bundle.main.resourceURL else { return }
        modelMenu.removeAllItems()
        for name in ModelChoice.all {
            let manifest = try? ModelLocator.bundledManifest(resources: resources, name: name)
            var title = modelTitle(name, manifest: manifest)
            if downloadingModel, downloadContext?.1 == name, activeDownloader?.isCancelled == false {
                title = L10n.format(.modelDownloading, title, downloadPercent)
            } else if let manifest, ModelLocator.existing(resources: resources, manifest: manifest) == nil {
                title = L10n.format(.modelNeedsDownload, title)
            }
            let item = NSMenuItem(title: title, action: #selector(selectModel(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = name
            item.state = name == selectedModel ? .on : .off
            modelMenu.addItem(item)
        }
    }

    /// "Qwen3-ASR 0.6B: smaller, faster (about 1.0 GB)", shared by the menu
    /// and the first-launch choice.
    private func modelTitle(_ name: String, manifest: ModelManifest?) -> String {
        let bytes = manifest?.files.reduce(Int64(0)) { $0 + $1.size } ?? 0
        return L10n.format(name.contains("0.6B") ? .modelSmall : .modelLarge,
                           Double(bytes) / 1_000_000_000)
    }

    /// A request sent to a daemon and not answered yet, or a recording still
    /// being taken to be sent. Switching would stop that daemon, so its
    /// result could be lost.
    private var hasPendingTranscriptions: Bool {
        daemon.hasPendingRequests || retiredDaemons.contains { $0.hasPendingRequests } || micEngine.stopsPending
    }

    @objc private func selectModel(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, ModelChoice.all.contains(name) else { return }
        guard !relaunching else { return }
        guard case .idle = mode else { flashStatusText(L10n.text(.modelSwitchBusy)); return }
        guard !hasPendingTranscriptions else { flashStatusText(L10n.text(.modelSwitchPending)); return }
        // Re-choosing the current model only matters if its daemon died.
        if name == selectedModel && !daemonHasExited { return }
        selectedModel = name
        UserDefaults.standard.set(name, forKey: ModelChoice.defaultsKey)
        buildModelMenu()
        switchModel()
    }

    /// Stop the current daemon and load the selected model. What happens to
    /// a download already running is decided by ModelSwitch.action: switching
    /// to a model on this Mac keeps it going in the background; switching to
    /// the model it is for just waits for it; switching to another model that
    /// needs a download stops it (partial files stay for resume) and loads
    /// the selected model once its thread has stopped.
    private func switchModel() {
        defer { refreshBackgroundDownloadItem() }
        // A download already told to stop (Cancel Download) is not kept or
        // followed: wait for it to end, then load the selected model.
        if downloadingModel && activeDownloader?.isCancelled == true { switchWaitingForDownload = true }
        let resources = Bundle.main.resourceURL
        let targetOnDisk = resources.flatMap { resources in
            (try? ModelLocator.bundledManifest(resources: resources, name: selectedModel))
                .flatMap { ModelLocator.existing(resources: resources, manifest: $0) }
        } != nil
        let running = downloadingModel && !switchWaitingForDownload ? downloadContext?.1 : nil
        let action = ModelSwitch.action(target: selectedModel, targetOnDisk: targetOnDisk, downloading: running)
        modelGeneration += 1
        retryTimer?.invalidate(); retryTimer = nil
        retryDeadline = nil
        retryAttempt = 0
        downloadSpaceError = false
        downloadCancelled = false
        downloadFailureReason = nil
        // Choosing the model of a stopped background download loads (or
        // downloads) it as the selected one: its menu line is done.
        if downloadContext?.1 == selectedModel { backgroundStop = nil }
        retireDaemon()
        ready = false
        daemonHasExited = false
        refreshPermissionMenu()
        switch action {
        case .load:
            downloadWindow.hide()
            if downloadingModel {
                // A stop already requested by an earlier switch: wait for it.
                setStatus(.checking)
                return
            }
            prepareDaemon()
        case .loadKeepingDownload:
            prepareDaemon()
        case .followDownload:
            setStatusText(self.downloadStatusText())
            downloadWindow.show()
        case .cancelDownloadThenLoad:
            downloadWindow.hide()
            switchWaitingForDownload = true
            activeDownloader?.cancel()
            setStatus(.checking)
        }
    }

    /// Replace the daemon with a fresh, unstarted one. selectModel only gets
    /// here with no request pending; should the old one still answer a
    /// push-to-talk request, its text is pasted. Its other callbacks are dropped.
    private func retireDaemon() {
        let old = daemon
        daemon = Daemon()
        wireDaemon(daemon)
        old.onReady = nil
        old.onError = nil
        old.onSegment = nil
        guard old.isRunning else { old.onText = nil; old.onExit = nil; return }
        old.onExit = { [weak self, weak old] _ in
            self?.retiredDaemons.removeAll { $0 === old }
        }
        retiredDaemons.append(old)
        old.retire()
    }

    private func scheduleDownloadRetry() {
        let delays = [10.0, 30.0, 60.0]
        let delay = retryAttempt < delays.count ? delays[retryAttempt] : 300.0
        retryAttempt += 1
        retryDeadline = Date().addingTimeInterval(delay)
        updateRetryCountdown()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateRetryCountdown()
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func updateRetryCountdown() {
        guard let deadline = retryDeadline else { return }
        let seconds = max(0, Int(ceil(deadline.timeIntervalSinceNow)))
        if seconds == 0 {
            retryModelDownload(automatic: true)
        } else {
            setStatusText(L10n.format(.downloadRetry, seconds))
            if let context = downloadContext {
                downloadWindow.showFailed(model: Self.modelDisplayName(context.1),
                                          reason: downloadFailureReason ?? "", retryIn: seconds)
            }
        }
    }

    private func setStatus(_ key: L10n.Key) {
        setStatusText(L10n.text(key))
    }

    /// The text is evaluated again each time the line is shown, so it
    /// follows an Interface Language change.
    private func setStatusText(_ text: @escaping @autoclosure () -> String) {
        statusText = text
        updateDisplayedStatus()
    }

    private func updateDisplayedStatus() {
        // Both are required. Without Accessibility (but with Input
        // Monitoring turned on by the user) the hotkey and recording still
        // work, but the text only reaches the clipboard.
        let blocked = !missingPermissions.isEmpty
        readyItem.title = micEngine.isWedged ? L10n.text(.micNotResponding) :
            tapNeedsRestart && ready ? L10n.text(.tapFailed) :
            (ready && blocked ? L10n.text(.useAfterAuthorization) : displayedStatus)
        // Clickable while downloading (reopens the window) and after a
        // failure or cancel (downloads again).
        let clickable = foregroundDownloading || retryDeadline != nil || downloadSpaceError || downloadCancelled
        readyItem.target = clickable ? self : nil
        readyItem.action = clickable ? #selector(statusLineClicked) : nil
        switch mode {
        case .locked: setIcon("locked")
        case .ptt, .lockStarting: setIcon("recording")
        case .finalizing: setIcon("working")
        case .idle:
            // Push-to-talk requests still unanswered (or still being taken)
            // keep the "working" icon.
            if foregroundDownloading || daemon.hasPendingRecordings || micEngine.stopsPending ||
                displayedStatus == L10n.text(.loading) || displayedStatus == L10n.text(.checking) {
                setIcon("working")
            } else {
                setIcon(micEngine.isWedged || tapNeedsRestart || blocked && ready || !ready ? "error" : "idle")
            }
        }
    }

    private func checkPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let accessibility = AXIsProcessTrusted()
        var missing: [L10n.Key] = []
        if mic != .authorized { missing.append(.microphone) }
        if !accessibility { missing.append(.accessibility) }
        // A permission missing at the last check is granted now (and this
        // process sees it): say so, and bring the Permissions window to the
        // front (once, at this change), over System Settings.
        let before = permissionsChecked ? permissionSnapshot : nil
        permissionsChecked = true
        missingPermissions = missing
        let regained = PermissionGuide.gainedPermission(before: before, after: permissionSnapshot)
        permissionWindow.update(permissionSnapshot)
        if regained { permissionWindow.show() }

        // The hotkey tap is tried in this process first, on every check:
        // with Accessibility on, or with Input Monitoring the user turned on
        // by themselves (CGPreflightListenEventAccess only reads it and never
        // prompts). Without either nothing is attempted, so no system
        // dialog comes up by itself.
        if accessibility || CGPreflightListenEventAccess() {
            if !hotkey.isListening { tapNeedsRestart = !hotkey.start() }
            else { tapNeedsRestart = false }
        }
        if accessibility && !hotkey.isListening {
            if tapFailingSince == nil { tapFailingSince = Date() }
        } else {
            tapFailingSince = nil
        }
        refreshPermissionMenu()
        updateDisplayedStatus()
        if regained { flashStatusText(L10n.text(.permissionsActive), duration: 2.5) }

        // Keeps checking while a permission is missing, and while the hotkey
        // tap fails with Accessibility on (retried here, then maybe a
        // relaunch).
        if missing.isEmpty && tapFailingSince == nil {
            permissionTimer?.invalidate()
            permissionTimer = nil
        } else {
            if permissionTimer == nil {
                let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
                    self?.checkPermissions()
                }
                RunLoop.main.add(timer, forMode: .common)
                permissionTimer = timer
            }
            // Accessibility shows up in this process (AXIsProcessTrusted is
            // live): only a missing Microphone, or a hotkey tap that keeps
            // failing here with Accessibility on, needs the child process
            // (and maybe a relaunch).
            if PermissionRelaunch.needsFreshCheck(microphone: mic == .authorized, hotkeyStuck: hotkeyStuck) {
                probeFreshPermissions()
            }
        }
        // No system permission request here (PermissionGuide.requestAction
        // with .launch or .statusCheck is .nothing): the system prompts come
        // up only from a click in the Permissions window or the menu.
    }

    /// The system Microphone prompt; the answer triggers a new check.
    private func requestMicrophone() {
        microphoneRequestPending = true
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async {
                self?.microphoneRequestPending = false
                self?.checkPermissions()
            }
        }
    }

    /// Turn On in the Permissions window or an "Open … settings" menu item
    /// (PermissionGuide.requestAction). Microphone never asked: the system
    /// prompt only. Accessibility: the system request only, whose prompt
    /// opens System Settings and puts VoiceInput in the list; a later click
    /// (the prompt may not have come up) opens System Settings. A few
    /// seconds after the first click, if it is still off, the Permissions
    /// window also offers the app icon to drag into the list in case it is
    /// not there. Otherwise System Settings at the matching page.
    private func turnOnPermission(_ permission: PermissionRelaunch.Permission) {
        fastProbeUntil = Date().addingTimeInterval(5 * 60)
        let status: PermissionGuide.MicrophoneStatus
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: status = .granted
        case .notDetermined: status = .notAsked
        default: status = .denied
        }
        let action = PermissionGuide.requestAction(permission, trigger: .userClick, microphone: status,
                                                   microphoneRequestPending: microphoneRequestPending,
                                                   accessibilityPromptedAt: accessibilityPromptedAt, now: Date())
        if permission == .accessibility { permissionWindow.noteTurnOnClicked(permission) }
        switch action {
        case .nothing:
            return
        case .microphonePrompt:
            requestMicrophone()
        case .accessibilityPrompt:
            accessibilityPromptedAt = Date()
            // The click may come from the menu, with another app in front:
            // the request is made for the active app.
            NSApp.activate(ignoringOtherApps: true)
            // The prompt is asynchronous (AXUIElement.h).
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .openSettings:
            openSettingsPane(permission == .microphone ? "Privacy_Microphone" : "Privacy_Accessibility")
        }
    }

    private static func permission(_ key: L10n.Key) -> PermissionRelaunch.Permission {
        switch key {
        case .microphone: return .microphone
        default: return .accessibility
        }
    }

    /// Ask a fresh child process whether it can use what this process
    /// cannot: the Microphone, or the hotkey tap (see PermissionRelaunch). Every
    /// tick for 5 minutes after launch, a permission request or a click on
    /// an "Open … settings" item; every 10th tick (15 s) otherwise.
    private func probeFreshPermissions() {
        permissionTicks += 1
        guard !permissionProbeRunning, !relaunching,
              Date() < fastProbeUntil || permissionTicks % 10 == 0,
              let executable = Bundle.main.executableURL else { return }
        permissionProbeRunning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let fresh = Self.freshPermissions(executable: executable)
            DispatchQueue.main.async {
                guard let self else { return }
                self.permissionProbeRunning = false
                if let fresh { self.relaunchIfPermissionsChanged(fresh: fresh) }
            }
        }
    }

    /// Runs this app's executable with PermissionRelaunch.statusArgument; it
    /// prints one status line and exits before any UI starts. Off main.
    private static func freshPermissions(executable: URL) -> PermissionRelaunch.Abilities? {
        let process = Process()
        process.executableURL = executable
        process.arguments = [PermissionRelaunch.statusArgument]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch {
            NSLog("VoiceInput: permission check process failed: %@", error.localizedDescription)
            return nil
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return PermissionRelaunch.parse(String(decoding: data, as: UTF8.self))
    }

    /// The hotkey tap has failed here with Accessibility on for a while
    /// (PermissionRelaunch.hotkeyStuck).
    private var hotkeyStuck: Bool {
        PermissionRelaunch.hotkeyStuck(accessibility: !missingPermissions.contains(.accessibility),
                                       listening: hotkey.isListening, tapFailingSince: tapFailingSince, now: Date())
    }

    /// A granted permission this process cannot use takes a relaunch: a
    /// Microphone grant it cannot see, or Accessibility on while the hotkey
    /// tap keeps failing here and a fresh process can create it. Only when
    /// nothing would be lost: not while recording or dictating, not with a
    /// transcription outstanding, not under an alert.
    private func relaunchIfPermissionsChanged(fresh: PermissionRelaunch.Abilities) {
        let stale = PermissionRelaunch.staleGrants(microphone: !missingPermissions.contains(.microphone),
                                                   hotkeyStuck: hotkeyStuck, fresh: fresh)
        var recording = graceTimer != nil || micEngine.engineMayRun
        if case .idle = mode {} else { recording = true }
        let conditions = PermissionRelaunch.Conditions(
            staleGrants: stale, triedBefore: permissionsTriedBefore, recording: recording,
            transcriptionsPending: hasPendingTranscriptions, modalOpen: NSApp.modalWindow != nil)
        guard !relaunching, PermissionRelaunch.shouldRelaunch(conditions) else { return }
        NSLog("VoiceInput: permissions granted outside this process (%@); relaunching",
              stale.map(\.rawValue).sorted().joined(separator: ","))
        relaunch(tried: stale.union(permissionsTriedBefore)) { [weak self] in
            // Could not start the new instance: the menu's Restart item is
            // the way out.
            self?.tapNeedsRestart = true
            self?.refreshPermissionMenu()
            self?.updateDisplayedStatus()
        }
    }

    /// Start a new instance and quit this one once it is running. The new
    /// instance waits for this process to exit before it starts its hotkey.
    /// Queued pastes finish first, then this instance's daemons are stopped
    /// (and have exited) so two model loads never overlap. A running
    /// download is resumed by the new instance from its partial files; one
    /// in the background stays in the background there.
    private func relaunch(tried: Set<PermissionRelaunch.Permission>, onFailure: @escaping () -> Void) {
        guard !relaunching else { return }
        relaunching = true
        pasteQueue.async {
            DispatchQueue.main.async { [weak self] in
                self?.stopDaemonsForRelaunch { [weak self] daemonWasRunning in
                    guard let self else { return }
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.createsNewApplicationInstance = true
                    // A permission relaunch opens the Permissions window
                    // there: in front, not behind System Settings.
                    configuration.activates = PermissionRelaunch.activatesNewInstance(tried: tried)
                    configuration.arguments = PermissionRelaunch.relaunchArguments(
                        pid: getpid(), tried: tried,
                        hideDownloadWindow: self.foregroundDownloading && !self.downloadWindow.isVisible,
                        backgroundDownload: self.backgroundLine == .downloading ? self.downloadContext?.1 : nil)
                    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            if let error {
                                NSLog("VoiceInput restart failed: %@", error.localizedDescription)
                                self.relaunching = false
                                // This instance goes on: load the model again.
                                if daemonWasRunning || self.loadAfterFailedRelaunch { self.restartDaemon() }
                                self.loadAfterFailedRelaunch = false
                                onFailure()
                            } else {
                                self.activeDownloader?.cancel()
                                NSApp.terminate(nil)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Before a relaunch: stop the current and any retired daemon and wait
    /// until their processes have exited (Daemon.stop kills one that does
    /// not). Their callbacks are dropped. `completion` gets whether the
    /// current daemon was running.
    private func stopDaemonsForRelaunch(completion: @escaping (Bool) -> Void) {
        let wasRunning = daemon.isRunning
        let running = ([daemon] + retiredDaemons).filter { $0.isRunning }
        retiredDaemons.removeAll()
        let group = DispatchGroup()
        for target in running {
            target.onReady = nil; target.onText = nil; target.onError = nil
            target.onSegment = nil; target.onExit = nil
            group.enter()
            target.stop(timeout: 3) { group.leave() }
        }
        group.notify(queue: .main) { completion(wasRunning) }
    }

    /// A fresh daemon for the selected model (the relaunch did not happen).
    private func restartDaemon() {
        daemon = Daemon()
        wireDaemon(daemon)
        ready = false
        daemonHasExited = false
        refreshPermissionMenu()
        prepareDaemon()
    }

    private func refreshPermissionMenu() {
        guard let menu = statusItem.menu else { return }
        // Called on every permission check (every 1.5 s while one is
        // missing): rebuild the lines only when they would change.
        let state = PermissionGuide.MenuState(missing: missingPermissions.map(Self.permission),
                                              restart: tapNeedsRestart || daemonHasExited)
        guard state != permissionMenuState else { return }
        permissionMenuState = state
        for item in menu.items where (400...403).contains(item.tag) { menu.removeItem(item) }
        var index = 1
        // One heading for every missing permission: both are required.
        if !missingPermissions.isEmpty {
            let names = missingPermissions.map { L10n.text($0) }.joined(separator: L10n.chinese ? "、" : ", ")
            let heading = NSMenuItem(title: L10n.format(.authNeeded, names),
                                     action: #selector(showPermissionWindow), keyEquivalent: "")
            heading.target = self
            heading.tag = 401
            menu.insertItem(heading, at: index)
            index += 1
        }
        for key in missingPermissions {
            let item = NSMenuItem(title: L10n.format(.openSetting, L10n.text(key)),
                                  action: #selector(openPermissionSetting(_:)), keyEquivalent: "")
            item.tag = 400
            item.target = self
            item.representedObject = Self.permission(key).rawValue
            menu.insertItem(item, at: index)
            index += 1
        }
        if tapNeedsRestart || daemonHasExited {
            let item = NSMenuItem(title: L10n.text(.restart), action: #selector(restartApp), keyEquivalent: "")
            item.tag = 403
            item.target = self
            menu.insertItem(item, at: index)
        }
    }

    /// "Open … settings" in the menu: the same as Turn On in the window.
    @objc private func openPermissionSetting(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              let permission = PermissionRelaunch.Permission(rawValue: name) else { return }
        turnOnPermission(permission)
    }

    private func openSettingsPane(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// A missing-permission heading in the menu: the Permissions window.
    @objc private func showPermissionWindow() {
        fastProbeUntil = Date().addingTimeInterval(5 * 60)
        permissionWindow.show()
    }

    @objc private func restartApp() {
        relaunch(tried: permissionsTriedBefore) { [weak self] in
            self?.showAlert(L10n.text(.restartError))
        }
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        let status = service.status
        if status == .requiresApproval {
            let alert = NSAlert()
            alert.messageText = L10n.text(.loginItemApproval)
            alert.addButton(withTitle: L10n.text(.openLoginSettings))
            alert.addButton(withTitle: L10n.text(.alertOK))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
            return
        }
        if status == .enabled {
            do { try service.unregister() }
            catch {
                NSLog("VoiceInput login item failed: %@", error.localizedDescription)
                showAlert(L10n.text(.loginItemError))
            }
            loginItem.state = service.status == .enabled ? .on : .off
            return
        }
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let apps = ["/Applications/", FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").path + "/"]
        guard !path.contains("/AppTranslocation/"),
              apps.contains(where: { path.hasPrefix($0) }) else {
            showAlert(L10n.text(.moveToApplications))
            return
        }
        do {
            try service.register()
            loginItem.state = service.status == .enabled ? .on : .off
        } catch {
            NSLog("VoiceInput login item failed: %@", error.localizedDescription)
            showAlert(L10n.text(.loginItemError))
        }
    }

    private func showAlert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L10n.text(.alertOK))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        // Ready by the time the Microphone submenu opens (hot-plugged mics).
        if menu === statusItem.menu { refreshMicDevices() }
    }

    // A CoreAudio call stuck on the audio queue must not hold up quitting:
    // a quick teardown gets a moment to finish, a stuck call does not.
    func applicationWillTerminate(_ notification: Notification) {
        if !recorder.waitForAudioQueue(timeout: 0.3) { _exit(0) }
    }

    private func handlePress() {
        switch mode {
        case .idle:
            guard !relaunching else { return }
            guard ready && !missingPermissions.contains(.microphone) else {
                if foregroundDownloading { flashStatusText(L10n.text(.downloadingShort)) }
                return
            }
            if let tapEnd = lastTapEnd, Date().timeIntervalSince(tapEnd) <= Tuning.doubleTapWindow {
                lastTapEnd = nil
                graceTimer?.invalidate(); graceTimer = nil
                enterLockedMode()
            } else {
                startPTT()
            }
        case .ptt:
            break  // cannot re-press while held
        case .lockStarting:
            // Long dictation still waits for its mic (the Return tap is not
            // in yet): this press cancels it. No session, no sound.
            suppressNextRelease = true
            mode = .idle
            stopMic()
            showIdleIconIfIdle()
        case .locked:
            suppressNextRelease = true  // consumed by the state machine: no tap bookkeeping
            beginFinalize(byEnter: false)
        case .finalizing(let startedAt):
            suppressNextRelease = true
            if Date().timeIntervalSince(startedAt) >= Tuning.abortDebounce {
                finishFinalize(reason: "aborted by user")
            }
            // < debounce: ignored — a habitual double-tap exit must not drop
            // the in-flight trailing segment.
        }
    }

    private func handleRelease() {
        if suppressNextRelease { suppressNextRelease = false; return }
        guard case .ptt(let pressedAt) = mode else { return }
        let hold = Date().timeIntervalSince(pressedAt)
        mode = .idle
        startCueTimer?.invalidate(); startCueTimer = nil
        if StartCue.isTap(heldFor: hold, tapMax: Tuning.tapMax) {
            // Tap: discard audio but keep the engine hot for the double-tap
            // window (an engine restart would swallow the lock session's first
            // words). No stop cue on the tap path; a tap held past
            // startCueDelay has already played the start cue (StartCue).
            recorder.discardKeepRunning()
            showIdleIconIfIdle()
            lastTapEnd = Date()
            let timer = Timer(timeInterval: Tuning.doubleTapWindow, repeats: false) { [weak self] _ in
                self?.graceTimer = nil
                self?.stopMic()
            }
            // .common: also while a menu is open.
            RunLoop.main.add(timer, forMode: .common)
            graceTimer = timer
        } else {
            stopPTT()
        }
    }

    // Capture first, cue after: the engine starts at the press so the first
    // words aren't cut off. The start cue waits startCueDelay (StartCue): a
    // quick first press of a double-tap plays nothing, the second only the
    // lock cue.
    private func startPTT() {
        // A live grace engine may still be running from a recent tap; reuse it.
        graceTimer?.invalidate(); graceTimer = nil
        lastTapEnd = nil
        // The press time is taken before the engine starts: a slow start
        // (device switch retries) must not shorten the hold, or a real
        // push-to-talk would be dropped as a tap.
        let pressedAt = Date()
        switch requestMic() {
        case .failFast:
            micStartFailed(notResponding: true, keyDown: true)
            return
        case .alreadyRunning, .join:
            recorder.discardKeepRunning()
        case .dispatch:
            break
        }
        mode = .ptt(pressedAt: pressedAt)
        setIcon("recording")
        // Still starting: the cue is scheduled when the start answers.
        if micEngine.isRunning { scheduleStartCue(pressedAt: pressedAt) }
    }

    private func scheduleStartCue(pressedAt: Date) {
        startCueTimer?.invalidate()
        let cueDelay = StartCue.delay(cueDelay: Tuning.startCueDelay, elapsed: Date().timeIntervalSince(pressedAt))
        let timer = Timer(timeInterval: cueDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.startCueTimer = nil
            var stillHeld = false
            if case .ptt(let current) = self.mode, current == pressedAt { stillHeld = true }
            if StartCue.plays(stillHeld: stillHeld, heldFor: Date().timeIntervalSince(pressedAt),
                              cueDelay: Tuning.startCueDelay) {
                Sounds.start()
            }
        }
        // .common: also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        startCueTimer = timer
    }

    /// Ask for a running capture engine. A new start runs on the audio
    /// queue under a watchdog, armed when it begins there; until then a
    /// backstop from now (MicStart). Its answer comes to micAnswered.
    private func requestMic() -> MicStart.StartAction {
        let action = micEngine.requestStart()
        if case .dispatch(let token) = action {
            recorder.start(began: { [weak self] in
                guard let self, self.micEngine.began(token: token) else { return }
                self.armMicWatchdog(token: token, after: Tuning.micStartTimeout)
            }, completion: { [weak self] ok in
                self?.micAnswered(token: token, ok: ok)
            })
            armMicWatchdog(token: token, after: MicStart.queueBackstopFactor * Tuning.micStartTimeout)
        }
        return action
    }

    private func armMicWatchdog(token: Int, after interval: TimeInterval) {
        micWatchdog?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.micTimedOut(token: token)
        }
        // .common: also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        micWatchdog = timer
    }

    /// A press of the right Command key is down for the engine.
    private var micKeyDown: Bool {
        switch mode {
        case .ptt, .lockStarting: return true
        case .idle, .locked, .finalizing: return false
        }
    }

    /// Nobody needs the engine any more: stop it on the audio queue.
    private func stopMic() {
        if micEngine.requestStop() { recorder.tearDown() }
    }

    private func micAnswered(token: Int, ok: Bool) {
        switch micEngine.answered(token: token, ok: ok) {
        case .ignore:
            break
        case .started:
            micWatchdog?.invalidate(); micWatchdog = nil
            switch mode {
            case .ptt(let pressedAt): scheduleStartCue(pressedAt: pressedAt)
            // The engine started for this lock entry: its audio so far is
            // the session's first words.
            case .lockStarting: beginLockedSession(keepCaptured: true)
            // A tap released while starting: the engine stays hot for the
            // double-tap window (graceTimer).
            case .idle, .locked, .finalizing: break
            }
        case .failed:
            micWatchdog?.invalidate(); micWatchdog = nil
            micStartFailed(notResponding: false, keyDown: micKeyDown)
        case .recovered(let tearDown):
            NSLog("VoiceInput: the stuck mic start returned; recorder idle again")
            if tearDown { recorder.tearDown() }
            updateDisplayedStatus()
        }
    }

    private func micTimedOut(token: Int) {
        guard case .notResponding(let waiter) = micEngine.timedOut(token: token, keyDown: micKeyDown) else { return }
        micWatchdog = nil
        NSLog("VoiceInput: mic start did not answer in time; failing presses until it returns")
        switch waiter {
        case .heldPress: micStartFailed(notResponding: true, keyDown: true)
        // No key is down: no sound, but no double-tap on a dead engine.
        case .releasedTap: micStartFailed(notResponding: true, keyDown: false)
        // The press already ended: only the message and the error icon.
        case .nobody: updateDisplayedStatus()
        }
    }

    /// The press's mic did not start: end it like a failed start always
    /// did (error icon, and the error sound while the key is still down;
    /// no recording state left behind). Stuck in CoreAudio: the menu's
    /// first line says so (updateDisplayedStatus).
    private func micStartFailed(notResponding: Bool, keyDown: Bool) {
        startCueTimer?.invalidate(); startCueTimer = nil
        switch mode {
        case .ptt, .lockStarting: mode = .idle
        case .idle, .locked, .finalizing: break
        }
        // The failed press is not a tap: no double-tap after it.
        graceTimer?.invalidate(); graceTimer = nil
        lastTapEnd = nil
        if notResponding { updateDisplayedStatus() }
        setIcon("error")
        if keyDown { Sounds.error() }
    }

    private func stopPTT() {
        setIcon("working")
        Sounds.stop()
        // The recording is taken once the engine has stopped, so a buffer
        // the tap is converting at the release (the last word) is in;
        // transcription starts when it arrives.
        switch micEngine.requestStopAndTake() {
        case .takeNow:
            transcribeRecording(recorder.takeRecording(stop: nil).recording)
        case .dispatch(let token):
            recorder.stopAndTakeRecording(stop: token, began: { [weak self] in
                self?.micStopBegan(token: token, purpose: .pushToTalk)
            }, completion: { [weak self] recording in
                guard let self else { return }
                if self.micStopAnswered(token: token) {
                    self.transcribeRecording(recording)
                } else if let (path, _) = recording {
                    PTTRecordings.remove(path)
                }
            })
            armMicStopWatchdog(token: token, purpose: .pushToTalk,
                               after: MicStart.queueBackstopFactor * Tuning.micStartTimeout)
        }
    }

    private func transcribeRecording(_ recording: (String, Double)?) {
        guard let (path, duration) = recording else { showIdleIconIfIdle(); return }
        guard duration >= minDuration else { PTTRecordings.remove(path); showIdleIconIfIdle(); return }
        if !daemon.transcribe(wavPath: path, language: language) { showIdleIconIfIdle() }
    }

    /// What a stop that takes the audio ends.
    private enum MicStopPurpose { case pushToTalk, trailingSegment }

    /// A stop gets a watchdog like a start: a backstop from the dispatch,
    /// replaced by Tuning.micStartTimeout once the stop begins on the audio
    /// queue (micStopBegan).
    private func armMicStopWatchdog(token: Int, purpose: MicStopPurpose, after interval: TimeInterval) {
        micStopWatchdogs[token]?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.micStopTimedOut(token: token, purpose: purpose)
        }
        // .common: also while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        micStopWatchdogs[token] = timer
    }

    private func micStopBegan(token: Int, purpose: MicStopPurpose) {
        guard micEngine.stopPending(token: token) else { return }
        armMicStopWatchdog(token: token, purpose: purpose, after: Tuning.micStartTimeout)
    }

    /// Stop `token` came back with its audio. True: that audio is the
    /// recording. False: drop it (the fallback went on without it).
    private func micStopAnswered(token: Int) -> Bool {
        micStopWatchdogs.removeValue(forKey: token)?.invalidate()
        switch micEngine.stopAnswered(token: token) {
        case .deliver:
            return true
        case .late:
            NSLog("VoiceInput: the stuck mic stop returned; its audio was already taken")
            updateDisplayedStatus()
            return false
        case .ignore:
            return false
        }
    }

    /// Stop `token` did not come back in time. Unless it already took the
    /// audio (then its answer is on the way), take what was captured so far
    /// here and go on with it; presses fail fast until the stop returns,
    /// with the message and icon of a stuck start (MicStart).
    private func micStopTimedOut(token: Int, purpose: MicStopPurpose) {
        micStopWatchdogs[token] = nil
        guard micEngine.stopPending(token: token) else { return }
        switch purpose {
        case .pushToTalk:
            let (taken, recording) = recorder.takeRecording(stop: token)
            guard micEngine.stopTimedOut(token: token, tookOver: taken) == .fellBack else { return }
            NSLog("VoiceInput: mic stop did not answer in time; using the audio captured so far")
            transcribeRecording(recording)
        case .trailingSegment:
            let (taken, trailing) = recorder.exitLocked(stop: token)
            guard micEngine.stopTimedOut(token: token, tookOver: taken) == .fellBack else { return }
            NSLog("VoiceInput: mic stop did not answer in time; using the audio captured so far")
            trailingTaken(trailing, stop: token)
        }
        updateDisplayedStatus()
    }

    private func enterLockedMode() {
        switch requestMic() {
        case .alreadyRunning: break
        case .dispatch, .join:
            // Never a "locked but not recording" zombie state: locked only
            // once the engine runs (micAnswered), idle if it fails.
            mode = .lockStarting
            setIcon("recording")
            return
        case .failFast:
            micStartFailed(notResponding: true, keyDown: true)
            return
        }
        // The engine ran since the tap: what it holds is the tap's grace
        // audio, not the session's.
        beginLockedSession(keepCaptured: false)
    }

    private func beginLockedSession(keepCaptured: Bool) {
        recorder.enterLocked(keepCaptured: keepCaptured, onSegmentCut: { [weak self] path in
            self?.sendSegment(path)
        })
        mode = .locked
        sentOrder.removeAll(); pendingIds.removeAll()
        segmentTexts.removeAll(); segmentWavs.removeAll()
        // Live-paste session setup: the frontmost app at lock entry is the
        // session's paste target; the clipboard is snapshotted once, restored
        // at session end (R4.1 session-level clipboard strategy).
        sessionTargetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        lastPastedScalar = nil
        backlog.removeAll()
        pasteQueue.async { Paster.sessionSnapshotClipboard() }
        // Backlog flush trigger: when the target app comes back frontmost,
        // wait ~400ms for the first responder to settle, re-check, then flush.
        // Registered only during locked/finalizing (removed in finishFinalize).
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.isSessionActive, !self.backlog.isEmpty else { return }
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier == self.sessionTargetPID else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.isSessionActive, !self.backlog.isEmpty else { return }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == self.sessionTargetPID else { return }
                self.flushBacklog()
            }
        }
        setIcon("locked")
        setStatus(.locked)
        Sounds.lock()
        enterTap.onEnter = { [weak self] in
            guard case .locked = self?.mode else { return }
            self?.beginFinalize(byEnter: true)
        }
        enterTap.start()
        let timer = Timer(timeInterval: Tuning.sessionTimeout, repeats: false) { [weak self] _ in
            guard case .locked = self?.mode else { return }
            self?.beginFinalize(byEnter: false)
        }
        // .common: the 30-minute cap also ends a session while a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        sessionTimer = timer
        // Device gone / lid closed: engine stops silently — salvage the session.
        // Registered only while locked (spec): the PTT path gains no new behavior.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            guard case .locked = self?.mode else { return }
            self?.beginFinalize(byEnter: false)
        }
    }

    private func sendSegment(_ path: String) {
        // A stale delivery after the session already finished must not leak an
        // id into the next session's bookkeeping. Keep the WAV for salvage.
        if case .idle = mode {
            NSLog("VoiceInput: dropped segment delivered after session end; WAV kept: %@", path)
            return
        }
        let id = nextSegmentId
        nextSegmentId += 1
        sentOrder.append(id)
        pendingIds.insert(id)
        segmentWavs[id] = path
        if !daemon.transcribe(wavPath: path, language: language, id: id) {
            // Not sent (daemon gone): no answer will come, so stop waiting
            // for it. Like a segment missing at finalize, its WAV is kept.
            NSLog("VoiceInput: segment %d not sent; WAV kept: %@", id, path)
            pendingIds.remove(id)
            segmentWavs.removeValue(forKey: id)
        }
    }

    /// Route a transcribed segment: live paste if the target app is frontmost
    /// (and no backlog is waiting — order must hold), otherwise backlog.
    private func deliverSegmentText(_ text: String) {
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if frontPID == sessionTargetPID, backlog.isEmpty {
            enqueueSessionPaste(text)
        } else {
            backlog.append(text)
        }
    }

    /// Flush the whole backlog as ONE paste (join rule applied). Caller has
    /// verified the target app is frontmost.
    private func flushBacklog() {
        guard !backlog.isEmpty else { return }
        let joined = Self.joinSegments(backlog)
        backlog.removeAll()
        enqueueSessionPaste(joined)
    }

    /// Apply the incremental CJK boundary rule against the last character
    /// pasted this session, then enqueue on the serial paste queue.
    private func enqueueSessionPaste(_ text: String) {
        guard let first = text.unicodeScalars.first else { return }
        var out = text
        if let last = lastPastedScalar, !(Self.isCJK(last) && Self.isCJK(first)) {
            out = " " + text
        }
        lastPastedScalar = text.unicodeScalars.last
        pasteQueue.async { Paster.pasteSessionText(out) }
    }

    private func beginFinalize(byEnter: Bool) {
        guard case .locked = mode else { return }
        mode = .finalizing(startedAt: Date())
        sessionTimer?.invalidate(); sessionTimer = nil
        if let observer = configObserver { NotificationCenter.default.removeObserver(observer); configObserver = nil }
        if byEnter { enterTap.stopAfterPendingKeyUp() } else { enterTap.stop() }
        setIcon("working")
        setStatus(.finishing)
        Sounds.finish()
        // The trailing segment is taken once the engine has stopped, so the
        // last words are in (as for push-to-talk); the session waits for it.
        switch micEngine.requestStopAndTake() {
        case .takeNow:
            trailingTaken(recorder.exitLocked(stop: nil).trailing, stop: nil)
        case .dispatch(let token):
            trailingStop = token
            recorder.stopAndExitLocked(stop: token, began: { [weak self] in
                self?.micStopBegan(token: token, purpose: .trailingSegment)
            }, completion: { [weak self] trailing in
                guard let self, self.micStopAnswered(token: token) else { return }
                self.trailingTaken(trailing, stop: token)
            })
            armMicStopWatchdog(token: token, purpose: .trailingSegment,
                               after: MicStart.queueBackstopFactor * Tuning.micStartTimeout)
        }
    }

    /// The trailing segment was taken (nil: it held no speech) by `stop`
    /// (nil: on the main thread, no engine ran). Dropped if the session it
    /// ends is over already (aborted, daemon exited); the WAV stays.
    private func trailingTaken(_ trailing: String?, stop: Int?) {
        guard case .finalizing = mode, stop == trailingStop else {
            if let trailing { NSLog("VoiceInput: dropped trailing segment taken after session end; WAV kept: %@", trailing) }
            return
        }
        trailingStop = nil
        // Drain any in-flight VAD cut first so it gets its id before the
        // trailing segment (otherwise the last sentence is dropped or reordered).
        recorder.flushPendingCuts()
        if let trailing { sendSegment(trailing) }
        if pendingIds.isEmpty {
            finishFinalize(reason: nil)
        } else {
            let wait = min(Double(pendingIds.count) * Tuning.finalizePerSegment, Tuning.finalizeCap)
            let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
                self?.finishFinalize(reason: "finalize timeout")
            }
            // .common: also while a menu is open.
            RunLoop.main.add(timer, forMode: .common)
            finalizeTimer = timer
        }
    }

    /// reason == nil means all segments arrived; otherwise timeout/abort/daemon
    /// exit — paste what we have, keep the missing WAVs, log their ids.
    private func finishFinalize(reason: String?) {
        guard case .finalizing = mode else { return }
        finalizeTimer?.invalidate(); finalizeTimer = nil
        // Still waiting for the trailing segment (aborted): it is dropped
        // when it comes (trailingTaken).
        trailingStop = nil
        mode = .idle
        if let reason = reason, !pendingIds.isEmpty {
            let kept = pendingIds.sorted().map { "\($0): \(segmentWavs[$0] ?? "?")" }
            NSLog("VoiceInput: %@ — missing segments kept on disk: %@", reason, kept.joined(separator: ", "))
            // A late daemon response must not delete a WAV we just promised to keep.
            for id in pendingIds { segmentWavs.removeValue(forKey: id) }
            // Stop counting them as pending in the daemon too, or a model
            // switch stays blocked; their late answers are dropped there.
            daemon.abandon(segments: pendingIds)
        }
        if let observer = activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            activationObserver = nil
        }
        // After a daemon-exit finalize ready is false: beginFinalize showed
        // "finishing", so put the exit title back.
        if ready { setStatus(.ready) } else if daemonHasExited { setStatusText(L10n.format(.daemonExited, self.daemonExitStatus)) }
        // A push-to-talk request sent before the session may still be running.
        showIdleIconIfIdle()
        // Remaining backlog: paste only if the target app is frontmost;
        // otherwise leave it unpasted — History is the recovery path, and the
        // menu bar briefly says so (data isn't lost, it just didn't land).
        let unpasted = backlog.count
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == sessionTargetPID {
            flushBacklog()
        } else if unpasted > 0 {
            backlog.removeAll()
            flashStatusText(L10n.format(.unpasted, unpasted))
        }
        // ONE History entry with the full session text, pasted or not.
        let parts = sentOrder.compactMap { segmentTexts[$0] }.filter { !$0.isEmpty }
        let combined = Self.joinSegments(parts)
        if !combined.isEmpty { refreshHistory(History.add(combined)) }
        // Finish after all queued pastes. If any segment lacked Accessibility,
        // leave the full History text on the clipboard and show one hint.
        pasteQueue.async { [weak self] in
            let copied = Paster.finishSessionClipboard(fullText: combined)
            if copied {
                DispatchQueue.main.async { self?.showClipboardOnly() }
            }
        }
        sessionTargetPID = nil
        lastPastedScalar = nil
        pendingIds.removeAll()
    }

    /// Boundary-character test shared by the full join (History) and the
    /// incremental live-paste rule — one definition, two callers.
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x303F, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xF900...0xFAFF, 0xFF00...0xFF65, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    /// CJK-aware join (spec: boundary characters, not the UI language).
    static func joinSegments(_ parts: [String]) -> String {
        return parts.reduce("") { acc, part in
            guard !acc.isEmpty else { return part }
            guard let last = acc.unicodeScalars.last, let first = part.unicodeScalars.first else { return acc + part }
            return (isCJK(last) && isCJK(first)) ? acc + part : acc + " " + part
        }
    }

    private func handleText(_ text: String) {
        // A push-to-talk result can arrive during a long-dictation session;
        // that session owns the icon then.
        showIdleIconIfIdle()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pasteQueue.async { [weak self] in
            if !Paster.paste(trimmed) {
                DispatchQueue.main.async { self?.showClipboardOnly() }
            }
        }
        refreshHistory(History.add(trimmed))
    }

    /// No Accessibility (revoked, say): the text is only on the clipboard.
    /// The menu bar says so, and a floating message at the top of the screen
    /// too, since the menu-bar hint is easy to miss.
    private func showClipboardOnly() {
        flashStatusText(L10n.text(.clipboardOnly))
        Toast.shared.show(L10n.text(.clipboardToast))
    }

    /// Back to the resting icon after a push-to-talk request is answered,
    /// but only when nothing else (recording, long dictation) owns the icon.
    /// While other push-to-talk requests are still unanswered,
    /// updateDisplayedStatus keeps the "working" icon.
    private func showIdleIconIfIdle() {
        guard case .idle = mode else { return }
        updateDisplayedStatus()
    }

    private func setIcon(_ state: String) {
        statusItem.button?.title = ""
        statusItem.button?.image = Icons.image(state)
    }

    private func langTitle() -> String { L10n.format(.language, langLabels[language] ?? language) }

    @objc private func toggleLang() {
        if case .locked = mode { flashLanguage(); return }
        if case .finalizing = mode { flashLanguage(); return }
        let index = languages.firstIndex(of: language) ?? 0
        language = languages[(index + 1) % languages.count]
        langItem.title = langTitle()
        flashLanguage()
    }

    // Briefly show the new language as text on the menu-bar item — the icon
    // alone gives no feedback that a switch happened.
    private func flashLanguage() {
        flashStatusText(langLabels[language] ?? language)
    }

    // Briefly replace the menu-bar icon with text (language switch, "N段→History"
    // hint), then restore the icon for the current mode — unless something else
    // changed the title in the meantime.
    private func flashStatusText(_ label: String, duration: TimeInterval = 1.2) {
        statusItem.button?.image = nil
        statusItem.button?.title = label
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.statusItem.button?.title == label else { return }
            switch self.mode {
            case .ptt, .lockStarting: self.setIcon("recording")
            case .locked: self.setIcon("locked")
            case .finalizing: self.setIcon("working")
            case .idle: self.updateDisplayedStatus()
            }
        }
    }

    private func refreshHistory(_ items: [String]) {
        historyMenu.removeAllItems()
        guard !items.isEmpty else {
            historyMenu.addItem(NSMenuItem(title: L10n.text(.empty), action: nil, keyEquivalent: ""))
            return
        }
        for entry in items {
            let label = String(entry.replacingOccurrences(of: "\n", with: " ").prefix(50))
            let item = NSMenuItem(title: label, action: #selector(copyHistory(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry
            historyMenu.addItem(item)
        }
    }

    // Copy the entry to the clipboard so it can be pasted into the intended
    // window — the recovery path when a popup stole focus.
    @objc private func copyHistory(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // Input picker. Defaults to the built-in mic (recorder.selectedDeviceID == nil),
    // re-applied on every launch; a manual choice overrides for the session only.
    private func buildMicMenu() {
        micMenu.removeAllItems()
        let builtIn = NSMenuItem(title: L10n.text(.builtIn), action: #selector(selectMic), keyEquivalent: "")
        builtIn.target = self
        builtIn.representedObject = nil
        builtIn.state = recorder.selectedDeviceID == nil ? .on : .off
        micMenu.addItem(builtIn)
        // The list read last (refreshMicDevices), never CoreAudio here: a
        // wedged CoreAudio must not freeze opening the menu.
        let builtInID = recorder.menuBuiltInID
        for device in recorder.menuInputDevices where device.id != builtInID {
            let item = NSMenuItem(title: device.name, action: #selector(selectMic), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: device.id)
            item.state = recorder.selectedDeviceID == device.id ? .on : .off
            micMenu.addItem(item)
        }
    }

    // Read the input devices off the main thread, then rebuild the submenu
    // (also while it is open).
    private func refreshMicDevices() {
        recorder.refreshMenuInputDevices { [weak self] in self?.buildMicMenu() }
    }

    // Rebuild the submenu from the last device list when it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === micMenu { buildMicMenu() }
        if menu === modelMenu { buildModelMenu() }
    }

    @objc private func selectMic(_ sender: NSMenuItem) {
        recorder.selectedDeviceID = (sender.representedObject as? NSNumber)?.uint32Value
        buildMicMenu()
    }

    // Interface Language submenu: Follow System, 中文, English.
    private func buildInterfaceLanguageMenu() {
        interfaceLanguageMenu.removeAllItems()
        let labels: [String: L10n.Key] = ["system": .interfaceLanguageSystem,
                                          "zh": .interfaceLanguageChinese,
                                          "en": .interfaceLanguageEnglish]
        let current = L10n.interfaceLanguage
        for choice in L10n.interfaceLanguageChoices {
            let item = NSMenuItem(title: L10n.text(labels[choice]!), action: #selector(selectInterfaceLanguage(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = choice
            item.state = choice == current ? .on : .off
            interfaceLanguageMenu.addItem(item)
        }
    }

    @objc private func selectInterfaceLanguage(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? String else { return }
        L10n.setInterfaceLanguage(choice)
        relabelMenu()
    }

    /// Show every menu line and both windows in the current interface language.
    private func relabelMenu() {
        permissionWindow.relabel()
        downloadWindow.relabel()
        updateDisplayedStatus()
        refreshBackgroundDownloadItem()
        permissionMenuState = nil
        refreshPermissionMenu()
        langItem.title = langTitle()
        interfaceLanguageRoot.title = L10n.text(.interfaceLanguageMenu)
        buildInterfaceLanguageMenu()
        micRoot.title = L10n.text(.micMenu)
        buildMicMenu()
        modelRoot?.title = L10n.text(.modelMenu)
        buildModelMenu()
        historyRoot.title = L10n.text(.history)
        refreshHistory(History.load())
        loginItem.title = L10n.text(.loginItem)
        quitItem.title = L10n.text(.quit)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

// Permission status child (see PermissionRelaunch): print what a fresh
// process can use and exit, before any UI or daemon starts. The hotkey: a
// fresh process reads listening as allowed once Accessibility is on (seen
// with CGPreflightListenEventAccess, which only reads); otherwise, with
// Accessibility on, it tries the tap itself. With neither, nothing is
// attempted, so no system dialog comes up.
if CommandLine.arguments.contains(PermissionRelaunch.statusArgument) {
    let abilities = PermissionRelaunch.Abilities(
        microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
        hotkey: CGPreflightListenEventAccess() || (AXIsProcessTrusted() && Hotkey.attemptListenTap()))
    print(PermissionRelaunch.format(abilities))
    fflush(stdout)
    exit(0)
}

// A write to the daemon's stdin after it exited must fail with EPIPE
// (handled in Daemon), not kill the app.
signal(SIGPIPE, SIG_IGN)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
