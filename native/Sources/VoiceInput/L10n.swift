import Foundation

/// Menu and alert language: the Interface Language menu choice, or the
/// first macOS preferred language when it is "Follow System".
/// The transcription language is deliberately independent.
enum L10n {
    /// UserDefaults key of the Interface Language choice: "system", "zh" or "en".
    static let interfaceLanguageKey = "VIInterfaceLanguage"
    static let interfaceLanguageChoices = ["system", "zh", "en"]

    /// Chinese UI or not. "zh" and "en" force the language; a missing or
    /// unknown setting ("system") follows the first preferred language.
    static func resolveChinese(setting: String?, preferredLanguages: [String]) -> Bool {
        switch setting {
        case "zh": return true
        case "en": return false
        default: return preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    /// The stored choice, "system" when missing or unknown.
    static var interfaceLanguage: String {
        let saved = UserDefaults.standard.string(forKey: interfaceLanguageKey) ?? "system"
        return interfaceLanguageChoices.contains(saved) ? saved : "system"
    }

    static private(set) var chinese = resolveChinese(
        setting: UserDefaults.standard.string(forKey: interfaceLanguageKey),
        preferredLanguages: Locale.preferredLanguages)

    /// Save the choice and switch text() to it; callers relabel what is on screen.
    static func setInterfaceLanguage(_ choice: String) {
        UserDefaults.standard.set(choice, forKey: interfaceLanguageKey)
        chinese = resolveChinese(setting: choice, preferredLanguages: Locale.preferredLanguages)
    }

    enum Key {
        case loading, checking, ready, downloading, downloadingShort
        case manifestError, bundledIncomplete, daemonError, daemonExited
        case downloadFailed, downloadRetry, diskSpace, diskFull, invalidManifest, allSourcesFailed, authNeeded
        case accessibility, microphone, openSetting, useAfterAuthorization
        case restart, restartError, tapFailed, loginItem, moveToApplications, loginItemError, loginItemApproval, openLoginSettings, alertOK
        case language, transcriptionChinese, transcriptionEnglish, transcriptionSwedish
        case micMenu, history, quit, empty, builtIn, micNotResponding
        case interfaceLanguageMenu, interfaceLanguageSystem, interfaceLanguageChinese, interfaceLanguageEnglish
        case modelMenu, modelSmall, modelLarge, modelNeedsDownload, modelSwitchBusy, modelSwitchPending
        case modelChoiceTitle, modelChoiceBody
        case locked, finishing, unpasted, clipboardOnly, clipboardToast
        case welcomeTitle, welcomeBody, welcomeButton
        case downloadWindowTitle, downloadWindowModel, downloadWindowProgress, downloadWindowPreparing
        case downloadBackground, downloadCancel, downloadDone, downloadWindowFailed, downloadAutoRetry
        case downloadRetryButton, downloadCancelled, diskSpaceShort, diskFullShort, permissionsActive
        case backgroundDownloading, backgroundDownloaded, modelDownloading
        case backgroundPaused, backgroundFailed
        case permissionWindowTitle, permissionHeadNeeded, permissionSubNeeded
        case permissionAllowed, permissionOpenButton, permissionProgress
        case permissionMicrophoneUse, permissionAccessibilityUse
        case permissionAddHint, permissionShowInFinder
        case permissionDoneTitle, permissionDoneBody, permissionDoneButton
    }

    static func text(_ key: Key) -> String {
        let pair: (String, String)
        switch key {
        case .loading: pair = ("正在加载模型…", "Loading model…")
        case .checking: pair = ("正在检查模型…", "Checking model…")
        case .ready: pair = ("就绪：按住右 ⌘ 说话", "Ready: hold Right ⌘ to speak")
        case .downloading: pair = ("正在下载模型… %d%%（%.1f / %.1f GB）", "Downloading model… %d%% (%.1f / %.1f GB)")
        case .downloadingShort: pair = ("正在下载模型…", "Downloading model…")
        case .manifestError: pair = ("模型清单出错，请查看“控制台”", "Model manifest error, see Console")
        case .bundledIncomplete: pair = ("包内模型不完整，请查看“控制台”", "Bundled model incomplete, see Console")
        case .daemonError: pair = ("转写服务出错，请查看“控制台”", "Transcription service error, see Console")
        case .daemonExited: pair = ("转写服务已退出（%d），请重启软件", "Transcription service exited (%d), restart the app")
        case .downloadFailed: pair = ("模型下载失败，点此重试", "Model download failed, click to retry")
        case .downloadRetry: pair = ("下载失败，%d 秒后重试（点此立即重试）", "Download failed, retrying in %d s (click to retry now)")
        case .diskSpace: pair = ("磁盘空间不足，还需要 %.1f GB，点此重试", "Not enough disk space, need %.1f GB more, click to retry")
        case .diskFull: pair = ("磁盘空间不足，请清理后点此重试", "Not enough disk space, free space and click to retry")
        case .invalidManifest: pair = ("模型清单无效", "Invalid model manifest")
        case .allSourcesFailed: pair = ("模型文件下载失败：%@", "Model file download failed: %@")
        case .authNeeded: pair = ("需要授权：%@", "Permission needed: %@")
        case .useAfterAuthorization: pair = ("授权后即可使用", "Ready after permissions are granted")
        case .accessibility: pair = ("辅助功能", "Accessibility")
        case .microphone: pair = ("麦克风", "Microphone")
        case .openSetting: pair = ("打开%@设置…", "Open %@ settings…")
        case .restart: pair = ("重新启动 VoiceInput", "Restart VoiceInput")
        case .restartError: pair = ("重启失败，请手动退出后再打开", "Restart failed, quit and reopen the app")
        case .tapFailed: pair = ("热键未启用，请重新启动 VoiceInput", "Hotkey unavailable, restart VoiceInput")
        case .loginItem: pair = ("开机自动启动", "Start at Login")
        case .moveToApplications: pair = ("请先把 VoiceInput 拖进“应用程序”文件夹再开启", "Move VoiceInput to Applications before enabling Start at Login")
        case .loginItemError: pair = ("开机启动设置失败，请稍后重试", "Start at Login failed, please try again")
        case .loginItemApproval: pair = ("请到“系统设置 › 通用 › 登录项”允许 VoiceInput 开机启动。", "Allow VoiceInput in System Settings › General › Login Items to start it at login.")
        case .openLoginSettings: pair = ("打开登录项设置", "Open Login Items Settings")
        case .alertOK: pair = ("好", "OK")
        case .language: pair = ("转写语言：%@  （⌘⇧L）", "Transcription language: %@  (⌘⇧L)")
        case .transcriptionChinese: pair = ("中文", "中文")
        case .transcriptionEnglish: pair = ("English", "English")
        case .transcriptionSwedish: pair = ("Svenska", "Svenska")
        case .micMenu: pair = ("麦克风", "Microphone")
        case .history: pair = ("历史记录", "History")
        case .quit: pair = ("退出 VoiceInput", "Quit VoiceInput")
        case .empty: pair = ("（空）", "(empty)")
        case .builtIn: pair = ("内置麦克风（默认）", "Built-in microphone (default)")
        case .micNotResponding: pair = ("麦克风没有响应，请退出 VoiceInput 再重新打开", "The microphone isn’t responding. Quit VoiceInput and open it again.")
        case .interfaceLanguageMenu: pair = ("界面语言", "Interface Language")
        case .interfaceLanguageSystem: pair = ("跟随系统", "Follow System")
        case .interfaceLanguageChinese: pair = ("中文", "中文")
        case .interfaceLanguageEnglish: pair = ("English", "English")
        case .modelMenu: pair = ("识别模型", "Speech Model")
        case .modelSmall: pair = ("Qwen3-ASR 0.6B：小、快（约 %.1f GB）", "Qwen3-ASR 0.6B: smaller, faster (about %.1f GB)")
        case .modelLarge: pair = ("Qwen3-ASR 1.7B：大、准（约 %.1f GB）", "Qwen3-ASR 1.7B: larger, more accurate (about %.1f GB)")
        case .modelNeedsDownload: pair = ("%@，需下载", "%@, download needed")
        case .modelSwitchBusy: pair = ("请先结束转写", "Finish dictation first")
        case .modelSwitchPending: pair = ("还在转写，请稍后再切换", "Still transcribing, try again shortly")
        case .modelChoiceTitle: pair = ("选择识别模型", "Choose a speech model")
        case .modelChoiceBody: pair = ("请先选择识别模型，点下面的按钮后开始下载，下载好后可以离线使用。以后可以在菜单栏图标的“识别模型”里更换。", "Choose a speech model. The download starts when you click a button below; once downloaded, the model works offline. You can change it later under Speech Model in the menu-bar menu.")
        case .locked: pair = ("长转写中：按右 ⌘ 或回车结束", "Long dictation: press Right ⌘ or Enter to finish")
        case .finishing: pair = ("正在结束长转写…", "Finishing long dictation…")
        case .unpasted: pair = ("%d 段未粘贴，已存入历史记录", "%d segments not pasted, saved in History")
        case .clipboardOnly: pair = ("没有辅助功能权限，文字已复制到剪贴板", "Accessibility permission missing, text copied to clipboard")
        case .clipboardToast: pair = ("没有辅助功能权限，字已复制，按 ⌘V 粘贴", "No Accessibility permission. Text copied, press ⌘V to paste")
        case .welcomeTitle: pair = ("欢迎使用 VoiceInput", "Welcome to VoiceInput")
        case .welcomeBody: pair = ("VoiceInput 在屏幕右上角的菜单栏里运行，没有窗口。\n接下来会打开一个权限窗口，缺哪项就点哪项的“去开启”：麦克风在弹出的框里点“允许”；辅助功能在系统设置的列表里把 VoiceInput 的开关打开。\n用法：按住右 ⌘ 说话，松开后文字会贴到光标处。", "VoiceInput runs in the menu bar at the top right of your screen and has no window.\nNext, a Permissions window opens: click Turn On for each one still missing. For Microphone, click “Allow” in the prompt. For Accessibility, turn on VoiceInput in the System Settings list.\nHold Right ⌘ to speak, then release to paste at the cursor.")
        case .welcomeButton: pair = ("知道了", "Got it")
        case .downloadWindowTitle: pair = ("下载识别模型", "Downloading Speech Model")
        case .downloadWindowModel: pair = ("正在下载“%@”", "Downloading %@")
        case .downloadWindowProgress: pair = ("已下载 %.1f / %.1f GB（%d%%）", "%.1f of %.1f GB downloaded (%d%%)")
        case .downloadWindowPreparing: pair = ("正在准备下载…", "Preparing the download…")
        case .downloadBackground: pair = ("在后台继续", "Continue in Background")
        case .downloadCancel: pair = ("取消下载", "Cancel Download")
        case .downloadDone: pair = ("下载完成，可以用了", "Download complete, ready to use")
        case .downloadWindowFailed: pair = ("下载失败：%@", "Download failed: %@")
        case .downloadAutoRetry: pair = ("%d 秒后自动重试", "Retrying automatically in %d s")
        case .downloadRetryButton: pair = ("重试", "Retry")
        case .downloadCancelled: pair = ("下载已取消，点此继续下载", "Download cancelled, click to resume")
        case .diskSpaceShort: pair = ("磁盘空间不足，还需要 %.1f GB", "Not enough disk space, need %.1f GB more")
        case .diskFullShort: pair = ("磁盘空间不足，请清理后重试", "Not enough disk space, free some space and retry")
        case .permissionsActive: pair = ("权限已生效", "Permissions active")
        case .backgroundDownloading: pair = ("后台下载“%@”：%d%%，点此查看", "Downloading %@ in the background: %d%%, click to view")
        case .backgroundDownloaded: pair = ("%@ 已下载好，可在菜单里切换", "%@ is downloaded, switch to it in the menu")
        case .modelDownloading: pair = ("%@，下载中 %d%%", "%@, downloading %d%%")
        case .backgroundPaused: pair = ("“%@”下载已暂停，点此继续", "%@ download paused, click to resume")
        case .backgroundFailed: pair = ("“%@”下载失败，点此查看", "%@ download failed, click to view")
        case .permissionWindowTitle: pair = ("权限设置", "Permissions")
        case .permissionHeadNeeded: pair = ("开两个权限就能用了", "Two permissions and you’re ready")
        case .permissionSubNeeded: pair = ("按住右 ⌘ 说话，松开就打字。\n开好以后会自动生效，不用重开 app。", "Hold Right ⌘ and speak; let go and it types.\nThey take effect on their own, no need to reopen the app.")
        case .permissionAllowed: pair = ("✓ 已开启", "✓ On")
        case .permissionOpenButton: pair = ("去开启", "Turn On")
        case .permissionProgress: pair = ("必需的 %d / %d 已开好", "%d of %d required on")
        case .permissionMicrophoneUse: pair = ("用来听你说话", "To hear what you say")
        case .permissionAccessibilityUse: pair = ("用来听右 ⌘ 键，并把字打到光标处", "To notice Right ⌘ and type the text at the cursor")
        case .permissionAddHint: pair = ("列表里找不到 VoiceInput？\n把下面这个图标拖进系统设置的列表里", "Can’t find VoiceInput in the list? Drag the icon below into the list in System Settings.")
        case .permissionShowInFinder: pair = ("在访达中显示", "Show in Finder")
        case .permissionDoneTitle: pair = ("可以用了", "Ready to go")
        case .permissionDoneBody: pair = ("按住右 ⌘ 说话，松开就打字。\n双击右 ⌘ 可以连续说一长段。", "Hold Right ⌘ and speak; let go and it types.\nDouble-tap Right ⌘ to dictate a long stretch.")
        case .permissionDoneButton: pair = ("好的", "OK")
        }
        return chinese ? pair.0 : pair.1
    }

    static func format(_ key: Key, _ arguments: CVarArg...) -> String {
        String(format: text(key), locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
    }
}
