# VoiceInput

[中文](#中文) | [English](#english)

## 中文

VoiceInput 是一个 Mac 菜单栏语音输入工具。语音识别用 [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) 模型，通过 MLX 在你自己的电脑上运行，录音不会上传。模型要联网下载一次，下载好的模型可以离线使用。

### 功能

- 按住右边的 Command 键说话，松开后文字贴到光标所在位置。
- Command+Shift+L 在中文、English、Svenska 三种转写语言之间切换，菜单里也能切。
- 菜单里的“界面语言”决定菜单和窗口用中文还是英文：跟随系统（默认）、中文、English。选好后菜单马上换，不用重启 app。它和转写语言是两个设置，互不影响。
- 中文里夹英文单词可以直接说。
- 长段锁定：双击右 Command 进入长段模式，不用一直按着。说话时按停顿分段转写，边说边贴到光标处。按回车或右 Command 结束，最长 30 分钟，到时自动结束。
- 菜单里的“历史记录”保留最近 10 条，点一条就复制到剪贴板。
- 菜单里可以选麦克风，也可以设置开机自动启动（需要先把 app 放进“应用程序”文件夹）。
- 注意：每次开始录音时，VoiceInput 会把系统的默认输入设备切到菜单里选中的麦克风（默认是内置麦克风，如果这台 Mac 有），之后不会改回去。这是有意的：这样蓝牙耳机不会被拿来录音、掉进低音质的通话模式，音乐照常从耳机播放。输出设备不受影响。菜单里选的麦克风只在本次运行有效，重新打开 app 后回到内置麦克风。
- 菜单里的“识别模型”可以在两个模型之间切换，见下面的[选择模型](#选择模型)。

### 系统要求

- Apple 芯片（M 系列）的 Mac
- macOS 14 或更新版本
- 磁盘空间：1.7B 模型约 2.5 GB，0.6B 模型约 1.0 GB，看你选哪个

### 下载安装

1. 到 [Releases](../../releases) 下载 `VoiceInput.app.zip`。
2. 解压，把 `VoiceInput.app` 拖进“应用程序”文件夹，然后打开。
3. 第一次启动会弹窗让你选识别模型（0.6B 或 1.7B，见[选择模型](#选择模型)），点了才开始下载。下载时会弹出一个小窗口显示进度，可以点“在后台继续”把它关掉，下载照常进行，之后点菜单栏图标菜单里的下载进度那一行能重新打开它。下载并校验完成后就可以用了。这个选择框只在全新安装时出现，下面几种情况不弹框：
   - 以前选过模型：直接用以前选的那个，本机还没有的话照常下载。
   - 没选过，但这台 Mac 上已经有下载好的完整模型（在 `~/Library/Application Support/VoiceInput/models/`）：直接用这个，不再下载。两个都有就用构建时定的默认模型（默认 1.7B）。
   - app 自带模型（用 `VARIANT=full` 构建的版本）：用自带的那个。

VoiceInput 平时没有窗口，只在屏幕右上角的菜单栏里显示一个麦克风图标。

### 选择模型

有两个模型：

- **Qwen3-ASR 0.6B**：小、快，约 1.0 GB。
- **Qwen3-ASR 1.7B**：大、准，约 2.5 GB。

全新安装第一次启动时会弹窗让你选一个（0.6B 是第一个按钮，直接按回车就选它），选好才开始下载。自带模型的 full 版本、本机已有下载好的模型，或者以前选过模型，都不弹窗，见上面的[下载安装](#下载安装)。以后可以点菜单栏图标，在“识别模型”里换。

还没下载过的模型会标“需下载”，选中后自动下载，下载完成并校验后自动换用。每次开始下载都会弹出进度窗口：“在后台继续”只关窗口，下载不停；“取消下载”会停下，已下载的部分留着，点菜单里那一行就接着下。下载失败时窗口里会写原因，点“重试”再下。

下载中途换回一个已经下载好的模型，会马上换过去，正在下载的那个不停，在后台继续下（窗口里照样能看进度，也能“取消下载”）。后台下载取消或失败后，菜单里留着一行“下载已暂停，点此继续”或“下载失败，点此查看”，点它接着下或重新打开窗口，正在用的模型不受影响。后台下完并校验后不会自动换过去，还是用你最后选的那个，菜单里它不再标“需下载”，菜单栏会闪一下“1.7B 已下载好，可在菜单里切换”，以后选它就直接换。两个模型都还没下载时，下载中途换成另一个，正在下载的会停下，已下载的部分留着，下次选回来时接着下。选择会记住，下次启动仍用它。正在录音、正在长段转写，或者还有一句没转写完时不能切换，等它完成再换。

两个模型都下载过的话，都保留在 `~/Library/Application Support/VoiceInput/models/`，来回切换不用重新下载。app 里没有删除模型的功能，想腾出空间可以自己删掉不用的那个文件夹。

### 首次需要的权限

VoiceInput 要用两项权限，两项都是必需的：

- **麦克风**：录音。
- **辅助功能**：监听右 Command 热键，并把文字打到光标处。没有它字打不出来。万一这项权限后来被关掉，转出的字至少会放进剪贴板，屏幕上方会弹一条提示，按 ⌘V 就能粘贴，但这只是兜底，不是正常用法。

第一次打开时，选好模型后（模型在后台继续下载），会弹出一个权限小窗口，一张卡片一个权限，写着用来干什么、开了没有，底下的进度条显示两项开了几项。app 启动时不会自己弹系统的授权框，只有你点某一项的“去开启”，才会请求这一项：辅助功能会弹出系统的授权框（问你是否允许 VoiceInput 控制这台 Mac），点框里的“打开系统设置”，会跳到对应页面，VoiceInput 已经在列表里，把它的开关打开就行。之前在这个框里点过拒绝的话，系统不会再弹框，这时隔几秒再点一次“去开启”，会直接打开系统设置里的这一页。有些 macOS 版本不会自动把 VoiceInput 加进列表，所以点过“去开启”约 3 秒后，如果辅助功能还没开，卡片下面会多一行提示“列表里找不到 VoiceInput？把下面这个图标拖进系统设置的列表里”，下面就是 VoiceInput 的图标，按住拖进系统设置的列表即可；旁边的“在访达中显示”会在访达里选中 VoiceInput。麦克风还没问过的话，点它只弹出系统的麦克风授权框，之前拒绝过才会跳到系统设置。如果下载进度窗口也开着，权限窗口在上面，下载窗口在下面，互不遮挡。

以后每次打开 app，两项里缺任何一项，这个窗口都会弹出来，菜单里也会提示缺哪几项。窗口里的状态会自动更新，两项都打开后，标题换成“可以用了”，下面写着怎么用，两张卡片都显示“✓ 已开启”，进度条走满，底下多一个“好的”按钮，约 5 秒后自己关掉；鼠标停在窗口上时不会关，移开后 2 秒再关，点“好的”马上关。窗口可以随时关掉，点菜单里缺权限的提示行能重新打开它，菜单里也有对应的“打开……设置”入口，点它和点“去开启”一样。

在系统设置里打开权限后不用自己重开 app，也不用回去找窗口：每打开一项，VoiceInput 的权限窗口都会回到最前面（不会一直抢焦点，只在开关打开的那一刻出来一次；你关掉窗口后，也只有下次有权限打开时才会再出来），两项都开好就显示“可以用了”。辅助功能打开后，VoiceInput 会马上试着启用热键；万一这个正在运行的 app 还用不了热键，它会自动重启一次（正在录音或转写时会等它结束）。重启后权限窗口会再弹出来并在最前面，两项都开好的话显示“可以用了”，约 5 秒后自己关掉，菜单栏也会闪一下“权限已生效”。

### 从源码构建

需要 Xcode 命令行工具（`swift`）和 [uv](https://docs.astral.sh/uv/)。

```bash
uv python install 3.12
uv venv --python 3.12 --managed-python .venv
uv pip sync --python .venv/bin/python --require-hashes requirements.lock
bash native/tools/fetch_mlx_wheels.sh
VARIANT=lite bash native/make_standalone.sh
```

`requirements.lock` 锁定了全部依赖（包括间接依赖）的版本和哈希，`requirements.txt` 只列直接依赖。改了 `requirements.txt` 之后，用 `requirements.lock` 开头注释里的那条命令重新生成。

产物在 `dist/lite/VoiceInput.app` 和 `dist/lite/VoiceInput.app.zip`。这个版本不带模型，第一次启动时下载。

默认用临时签名（ad-hoc），每次重新构建后 macOS 可能会要求重新授权。想避免的话见 [cert/README.md](cert/README.md)。

app 图标的源文件是 `icon/VoiceInput.svg`。改了它之后运行 `.venv/bin/python icon/make_icon.py`，重新生成仓库根目录的 `VoiceInput.icns`（需要 macOS 14 或更新）。

运行测试：

```bash
.venv/bin/python -m pytest -q -m "not slow"
```

### 许可证

代码采用 [MIT](LICENSE) 许可证。Qwen3-ASR 模型采用 Apache License 2.0。安装包里的 `Contents/Resources/Licenses/` 附有 VoiceInput 的 MIT 许可证、Qwen3-ASR 的许可证和说明。

## English

VoiceInput is a menu-bar dictation app for macOS. Speech recognition runs locally with the [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) model on MLX, so your audio stays on your Mac. Each model is downloaded once; a downloaded model works offline.

### Features

- Hold the right Command key, speak, release: the text is pasted at the cursor.
- Command+Shift+L cycles the transcription language between Chinese, English and Swedish (also in the menu).
- The Interface Language menu sets the language of the menu and windows: Follow System (the default), 中文 or English. The menu switches right away, no restart needed. It is separate from the transcription language.
- Mixed Chinese and English in one sentence works.
- Long dictation: double-tap right Command to lock recording on. Speech is split at pauses and pasted at the cursor as you go. Press Return or right Command to finish. Sessions stop automatically after 30 minutes.
- The History menu keeps the last 10 results. Click one to copy it to the clipboard.
- The menu also has a microphone picker and Start at Login (the app must be in Applications first).
- Note: each time recording starts, VoiceInput sets the system default input device to the microphone selected in the menu (the built-in microphone by default, if the Mac has one) and leaves it there. This is deliberate: it keeps Bluetooth headphones from being opened for input and dropping into low-quality call mode, so music keeps playing on them. The output device is not changed. A microphone picked in the menu lasts until the app quits; on the next launch it is the built-in microphone again.
- The Speech Model menu switches between two model sizes; see [Choosing a model](#choosing-a-model).

### Requirements

- A Mac with Apple silicon
- macOS 14 or later
- Disk space: about 2.5 GB for the 1.7B model or about 1.0 GB for the 0.6B model, depending on which you choose

### Install

1. Download `VoiceInput.app.zip` from [Releases](../../releases).
2. Unzip it, move `VoiceInput.app` to Applications, and open it.
3. On first launch a dialog asks you to choose a speech model (0.6B or 1.7B; see [Choosing a model](#choosing-a-model)). The download starts only after you choose, and a small window shows its progress. Continue in Background closes the window while the download goes on; the download line in the menu-bar menu opens it again. Once the model is downloaded and verified, it is ready. This dialog appears only on a fresh install. There is no dialog when:
   - A model was chosen before: the app uses it, and downloads it if it is not on this Mac yet.
   - None was chosen, but a complete model is already downloaded on this Mac (in `~/Library/Application Support/VoiceInput/models/`): the app uses that one and downloads nothing. If both are there, it uses the build's default model (1.7B unless built otherwise).
   - The app bundles a model (a `VARIANT=full` build): it uses the bundled one.

VoiceInput normally has no window. Look for the microphone icon in the menu bar.

### Choosing a model

There are two models:

- **Qwen3-ASR 0.6B**: smaller and faster, about 1.0 GB.
- **Qwen3-ASR 1.7B**: larger and more accurate, about 2.5 GB.

On the first launch of a fresh install, a dialog asks you to pick one (0.6B is the first button, so Return picks it), and nothing is downloaded until you do. There is no dialog in a full build with a bundled model, on a Mac that already has a downloaded model, or if a model was chosen before; see [Install](#install). To change it later, click the menu-bar icon and open Speech Model.

A model you have not downloaded yet is marked "download needed". Choosing it starts the download, and the app switches to it once the files are downloaded and verified. Every download opens the progress window: Continue in Background only closes the window; Cancel Download stops the download and keeps the part already downloaded, and clicking the download line in the menu resumes it. If a download fails, the window shows why and offers Retry.

If you switch back to a model that is already downloaded while a download is running, the app switches right away and the download keeps going in the background (the window still shows its progress, and Cancel Download still works). If a background download is cancelled or fails, the menu keeps a line ("download paused, click to resume" or "download failed, click to view") that resumes it or reopens the window; the model in use is not affected. When it is downloaded and verified, the app does not switch to it: your last choice stays. The model is no longer marked "download needed", the menu bar briefly shows "1.7B is downloaded, switch to it in the menu", and choosing it later switches instantly. If neither model is downloaded yet and you switch to the other one during a download, that download stops; the part already downloaded is kept and resumes the next time you choose that model. Your choice is remembered across launches. You cannot switch while recording, during long dictation, or while a transcription is still running; wait for it to finish.

Downloaded models stay in `~/Library/Application Support/VoiceInput/models/`, so switching back does not download again. The app has no button to delete a model; to free space, delete the folder of the one you no longer use.

### Permissions

VoiceInput uses two permissions, and both are required:

- **Microphone**: recording.
- **Accessibility**: listening for the right Command hotkey and typing the text at the cursor. Without it nothing gets typed. If this permission is turned off later, the text still goes to the clipboard and a message at the top of the screen tells you to press ⌘V, but that is only a fallback, not the normal way to use the app.

On first launch, after you choose a model (it keeps downloading in the background), a small Permissions window opens. It has one card per permission, saying what it is for and whether it is on, and a progress bar showing how many of the two are on. The app never brings up a system permission prompt by itself at launch; a permission is requested only when you click its Turn On button. For Accessibility that shows the system prompt ("VoiceInput would like to control this Mac…"); click Open System Settings in it to go to the matching page, where VoiceInput is already in the list, and switch it on. If you denied that prompt before, macOS does not show it again; then click Turn On once more a few seconds later and it opens that page in System Settings directly. Some macOS versions do not add VoiceInput to that list by themselves, so about 3 seconds after you click Turn On, if the permission is still off, the card also shows the VoiceInput icon with a line saying to drag it into the list in System Settings if VoiceInput is not there, plus a Show in Finder link that selects the app in Finder. For a microphone permission that was never asked for, it only shows the system's microphone prompt; System Settings opens only if it was denied before. If the download window is open too, the Permissions window sits above it so neither covers the other.

On every later launch, the window opens again while either one is missing, and the menu lists the missing ones. The window updates by itself: once both are on, its heading changes to "Ready to go" with a reminder of how to use it, both cards show "✓ On", the progress bar is full and an OK button appears below it; it closes itself about 5 seconds later. It stays open while the pointer is over it and closes 2 seconds after the pointer leaves; OK closes it at once. You can close it at any time; clicking a missing-permission line in the menu opens it again, and the menu also has a shortcut for each permission that works like Turn On.

You do not need to reopen the app after turning a permission on, or to go looking for its window: each time one is turned on, the VoiceInput Permissions window comes back to the front (once, when the switch turns on, not over and over; if you closed it, it comes back only when another permission turns on), and once both are on it shows "Ready to go". Once Accessibility is on, VoiceInput tries to start the hotkey right away; if the running app still cannot use it, VoiceInput restarts itself once (it waits until any recording or transcription has finished). After the restart the Permissions window opens again in front, showing "Ready to go" if both are on and closing itself about 5 seconds later, and the menu bar briefly shows "Permissions active".

### Build from source

You need the Xcode command line tools (`swift`) and [uv](https://docs.astral.sh/uv/).

```bash
uv python install 3.12
uv venv --python 3.12 --managed-python .venv
uv pip sync --python .venv/bin/python --require-hashes requirements.lock
bash native/tools/fetch_mlx_wheels.sh
VARIANT=lite bash native/make_standalone.sh
```

`requirements.lock` pins every dependency, including indirect ones, with hashes; `requirements.txt` lists only the direct ones. After changing `requirements.txt`, regenerate the lock with the command in its header comment.

The result is `dist/lite/VoiceInput.app` and `dist/lite/VoiceInput.app.zip`. This build has no model inside and downloads it on first launch.

Builds use an ad-hoc signature by default, so macOS may ask for permissions again after each rebuild. See [cert/README.md](cert/README.md) to avoid that.

The app icon is drawn from `icon/VoiceInput.svg`. After changing it, run `.venv/bin/python icon/make_icon.py` to regenerate `VoiceInput.icns` at the repo root (needs macOS 14 or later).

Run the tests:

```bash
.venv/bin/python -m pytest -q -m "not slow"
```

### License

The code is under the [MIT License](LICENSE). The Qwen3-ASR model is under the Apache License 2.0. The app includes VoiceInput's MIT license and the model's license and notice at `Contents/Resources/Licenses/`.
