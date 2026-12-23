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
- 某段录音没转写成功时，菜单栏和屏幕上方会提示，录音不会删掉，而是放进 `~/Library/Application Support/VoiceInput/Failed Recordings/`（最多留 20 个，最长 7 天；只清理 VoiceInput 自己放进去的录音，文件夹里别的东西不动）。万一连这个文件夹都写不进去（比如磁盘满了），提示会直说“录音也没能保存”，不会假装已保存。没听到说话时只提示“没听到说话”，不算失败。
- 松开右 Command 后马上退出 app，或者 app 意外退出，还没转写完的录音也会放进 Failed Recordings：退出时能挪的当场挪，来不及的下次启动时挪，并提示有几段。
- 打开 app 或切换模型后，加载期间屏幕上方会一直显示“正在加载模型”，加载好、权限也齐了就提示可以用了。
- 还不能用的时候按右 Command，屏幕上方会弹一条提示说明原因：正在下载模型（带进度）、模型加载中、下载失败或已取消、磁盘空间不足、模型文件损坏、转写服务已退出、没有麦克风权限、麦克风没启动成功。需要你处理的，提示里会写去哪点。
- 菜单里可以选麦克风，也可以设置开机自动启动（需要先把 app 放进“应用程序”文件夹）。
- 注意：每次开始录音时，VoiceInput 会把系统的默认输入设备切到菜单里选中的麦克风（默认是内置麦克风，如果这台 Mac 有），之后不会改回去。这是有意的：这样蓝牙耳机不会被拿来录音、掉进低音质的通话模式，音乐照常从耳机播放。输出设备不受影响。菜单里选的麦克风只在本次运行有效，重新打开 app 后回到内置麦克风。
- 菜单里的“识别模型”可以在两个模型之间切换，见下面的[选择模型](#选择模型)。

### 系统要求

- Apple 芯片（M 系列）的 Mac
- macOS 14 或更新版本（目前只在 macOS 27 上实测过，打不开请到 [Issues](../../issues) 反馈，并附上系统版本）
- 磁盘空间：1.7B 模型约 2.5 GB，0.6B 模型约 1.0 GB，看你选哪个

### 下载安装

1. 到 [Releases](../../releases) 下载 `VoiceInput.app.zip`。
2. 解压，把 `VoiceInput.app` 拖进“应用程序”文件夹，然后打开。
3. 第一次启动会弹窗让你选识别模型（0.6B 或 1.7B，见[选择模型](#选择模型)），点了才开始下载。下载时会弹出一个小窗口显示进度，可以点“在后台继续”把它关掉，下载照常进行，之后点菜单栏图标菜单里的下载进度那一行能重新打开它。下载并校验完成后就可以用了。这个选择框只在全新安装时出现，下面几种情况不弹框：
   - 以前选过模型：直接用以前选的那个。本机还没有它、但有另一个完整的模型时，先用另一个，选的那个在后台下载，下好自动切换；一个都没有就照常下载。
   - 没选过，但这台 Mac 上已经有下载好的完整模型（在 `~/Library/Application Support/VoiceInput/models/`）：直接用这个，不再下载。两个都有就用构建时定的默认模型（默认 1.7B）。
   - app 自带模型（用 `VARIANT=full` 构建的版本）：用自带的那个。

VoiceInput 平时没有窗口，只在屏幕右上角的菜单栏里显示一个麦克风图标。

### 选择模型

有两个模型：

- **Qwen3-ASR 0.6B**：小、快，约 1.0 GB。
- **Qwen3-ASR 1.7B**：大、准，约 2.5 GB。

全新安装第一次启动时会弹窗让你选一个（0.6B 是第一个按钮，直接按回车就选它），选好才开始下载。自带模型的 full 版本、本机已有下载好的模型，或者以前选过模型，都不弹窗，见上面的[下载安装](#下载安装)。以后可以点菜单栏图标，在“识别模型”里换。

还没下载过的模型会标“需下载”，选中后自动下载。现在用的模型能用的话，下载期间照常听写，下载完成并校验后自动切换（正在录音、长段转写或还有话没转写完时，等结束再切），屏幕上方会提示已切换。新模型加载失败会自动换回原来的。菜单里能看到正在用哪个、正在下载哪个和进度；这时不弹进度窗口，点菜单里的下载那一行可以打开。下载因网络失败会自动重试。下载途中退出 app，下次打开先用原来的模型，接着下。

还没有能用的模型时，下载会弹出进度窗口：“在后台继续”只关窗口，下载不停；“取消下载”会停下，已下载的部分留着，点菜单里那一行就接着下。下载失败时窗口里会写原因，点“重试”再下。

下载中途选回正在用的模型，就取消切换；下载中途换到另一个已经下载好的模型，会马上换过去。这两种情况，正在下载的那个都不停，在后台继续下（窗口里照样能看进度，也能“取消下载”）。后台下载取消或失败后，菜单里留着一行“下载已暂停，点此继续”或“下载失败，点此查看”，点它接着下或重新打开窗口，正在用的模型不受影响。后台下完并校验后不会自动换过去，还是用你最后选的那个，菜单里它不再标“需下载”，菜单栏会闪一下“1.7B 已下载好，可在菜单里切换”，以后选它就直接换。两个模型都还没下载时，下载中途换成另一个，正在下载的会停下，已下载的部分留着，下次选回来时接着下。选择会记住，下次启动仍用它。正在录音、正在长段转写，或者还有一句没转写完时，不能手动换到已下载的模型，等它完成再换。

下载好的模型加载失败、而且文件校验对不上时，菜单第一行会显示“模型文件已损坏，点此重新下载”，点了只重新下载坏掉的文件。如果这时另一个模型正在后台下载，会先停下它（已下载的部分留着），再开始修复，菜单显示“正在停止另一个模型的下载…”。新文件下载校验完、换上去之前，原来的模型文件夹一直在；换的时候出错会把原来的放回去。

两个模型都下载过的话，都保留在 `~/Library/Application Support/VoiceInput/models/`，来回切换不用重新下载。app 里没有删除模型的功能，想腾出空间可以自己删掉不用的那个文件夹。

### 首次需要的权限

VoiceInput 要用两项权限，两项都是必需的：

- **麦克风**：录音。
- **辅助功能**：监听右 Command 热键，并把文字打到光标处。没有它字打不出来。万一这项权限后来被关掉，转出的字至少会放进剪贴板，屏幕上方会弹一条提示，按 ⌘V 就能粘贴，但这只是兜底，不是正常用法。

第一次打开时，选好模型后（模型在后台继续下载），会弹出一个权限小窗口，一张卡片一个权限，写着用来干什么、开了没有，底下的进度条显示两项开了几项。app 启动时不会自己弹系统的授权框，只有你点某一项的“去开启”，才会请求这一项：辅助功能会弹出系统的授权框（问你是否允许 VoiceInput 控制这台 Mac），点框里的“打开系统设置”，会跳到对应页面，VoiceInput 已经在列表里，把它的开关打开就行。之前在这个框里点过拒绝的话，系统不会再弹框，这时隔几秒再点一次“去开启”，会直接打开系统设置里的这一页。有些 macOS 版本不会自动把 VoiceInput 加进列表，所以点过“去开启”约 3 秒后，如果辅助功能还没开，卡片下面会多一行提示“列表里找不到 VoiceInput？把下面这个图标拖进系统设置的列表里”，下面就是 VoiceInput 的图标，按住拖进系统设置的列表即可；旁边的“在访达中显示”会在访达里选中 VoiceInput。麦克风还没问过的话，点它只弹出系统的麦克风授权框，之前拒绝过才会跳到系统设置。如果下载进度窗口也开着，权限窗口在上面，下载窗口在下面，互不遮挡。

以后每次打开 app，两项里缺任何一项，这个窗口都会弹出来，菜单里也会提示缺哪几项。窗口里的状态会自动更新，两项都打开后，标题换成“可以用了”，下面写着怎么用，两张卡片都显示“✓ 已开启”，进度条走满，底下多一个“好的”按钮，约 5 秒后自己关掉；鼠标停在窗口上时不会关，移开后 2 秒再关，点“好的”马上关。窗口可以随时关掉，点菜单里缺权限的提示行能重新打开它，菜单里也有对应的“打开……设置”入口，点它和点“去开启”一样。

在系统设置里打开权限后不用自己重开 app，也不用回去找窗口：每打开一项，VoiceInput 的权限窗口都会回到最前面（不会一直抢焦点，只在开关打开的那一刻出来一次；你关掉窗口后，也只有下次有权限打开时才会再出来），两项都开好就显示“可以用了”。辅助功能打开后，VoiceInput 会马上试着启用热键；万一这个正在运行的 app 还用不了热键，它会自动重启一次（正在录音或转写时会等它结束）。重启后权限窗口会再弹出来并在最前面，两项都开好的话显示“可以用了”，约 5 秒后自己关掉，菜单栏也会闪一下“权限已生效”。

### 从源码构建

需要 Xcode 的 Swift 6.4 或更新（`swift --version` 查看；mlx-swift、mlx-audio-swift 要求 Swift 工具链 6.3，它们依赖的 swift-collections 要求 6.4）。语音识别用 [MLX Swift](https://github.com/ml-explore/mlx-swift) 和 [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift)，app 里没有 Python。识别在一个单独的子进程里跑：app 用自己的可执行文件启动 `VoiceInput --vi-worker <模型目录>`，通过管道一行一条 JSON 收发请求。菜单栏进程本身不碰 MLX，识别崩溃或卡住只会结束这个子进程（卡住的会被杀掉），录音和热键都还在，子进程会自动重开（两分钟内最多一次）。菜单栏先显示“正在重新启动”，等新的子进程加载好模型才提示“已重新启动，可以按右 ⌘ 说话了”。长段转写进行中碰上子进程退出，这次长段会结束：已经录下但没转写的部分（包括最后一段）放进 Failed Recordings，屏幕上方会说长段已结束、服务重启好后会再提示。app 退出（包括被强制结束）时，子进程会跟着马上退出，哪怕它正在加载模型或正在识别。

时间限制分两种：一种是“有人在等”的请求，最长可算 60 秒加录音长度，超时就当子进程卡死，杀掉重开；另一种是长段转写已经放弃等待的片段（结束时等太久、或用户中途放弃），它最多再占用子进程 5 秒，之后子进程会换一个新的，排在它后面的请求自动交给新进程，不会被连累失败。长段结束时等结果的时间单独算：每段 30 秒，最多 120 秒。

```bash
VARIANT=lite bash native/make_standalone.sh
```

还需要 Xcode 另外下载的 Metal Toolchain，没装的话打包脚本会报错并给出安装命令：`xcodebuild -downloadComponent MetalToolchain`。每次打包时，`native/tools/build_metallib.sh` 用 mlx-swift 自带的 `.metal` 源码编译 Metal 内核 `mlx.metallib`（部署目标 macOS 14.0，几秒钟），所以它总是和编进 app 的 MLX 对应。旧版 macOS 没有的 Swift 运行库（目前是 `libswiftCompatibilitySpan.dylib`）由 `native/tools/embed_swift_libs.sh` 从当前 Xcode 复制进 `Contents/Frameworks`。第一次构建要下载 Swift 依赖并编译 MLX，需要几分钟。

产物在 `dist/lite/VoiceInput.app` 和 `dist/lite/VoiceInput.app.zip`。这个版本不带模型，第一次启动时下载。`bash native/verify_standalone.sh dist/lite/VoiceInput.app 某个.wav` 检查安装包，并用 app 自己的可执行文件真实转写一次（不开界面）。发布前用 `bash native/verify_standalone.sh --release dist/lite/VoiceInput.app`：它用系统朗读生成中英文语音，先启动再停掉一个识别进程、在模型还没加载完时切换模型，然后转写并检查必须出现的词，签名检查不能跳过。lite 版用仓库 `models/` 里的模型。两种检查都会把 `mlx.metallib` 从源码重新编译一遍，要求和包里的逐字节相同；所以升级 Xcode 或 Metal Toolchain 之后，旧的包会通不过，要重新打包。

开发版：`bash native/make_app.sh` 生成 `native/VoiceInput.app`，用仓库里 `models/Qwen3-ASR-1.7B-MLX-8bit` 的模型（或环境变量 `VOICEINPUT_MODEL_DIR` 指定的目录）。

想让某些词（人名、品牌、术语）更容易认对，可以给识别加提示词：`defaults write io.github.ktiskatee.voiceinput VIVocabulary -array 词1 词2`，下一次转写起生效。不设就没有提示词。

默认用临时签名（ad-hoc），每次重新构建后 macOS 可能会要求重新授权。想避免的话见 [cert/README.md](cert/README.md)。

app 图标的源文件是 `icon/VoiceInput.svg`。改了它之后运行 `.venv/bin/python icon/make_icon.py`，重新生成仓库根目录的 `VoiceInput.icns`（需要 macOS 14 或更新）。

运行测试（Python 只用于测试和图标脚本；`voiceinput/` 里的 Python 版转写留作对照，慢测试会比较 Swift 和 Python 的转写结果是否一致）：

```bash
uv venv --python 3.12 --managed-python .venv
uv pip sync --python .venv/bin/python --require-hashes requirements.lock
.venv/bin/python -m pytest -q -m "not slow"
```

慢测试要先 `bash native/tools/build_metallib.sh`、`bash native/tools/swift_build.sh --product VoiceInput`，再 `bash native/tools/swift_build.sh --product vi-transcribe`（同一个脚本带同样的参数，免得重新编译 MLX；参数生成失败时脚本直接报错，不会不带参数去编译），并用 `VOICEINPUT_MODEL_DIR` 指向一个模型目录，然后 `.venv/bin/python -m pytest -q -m slow`。

### 许可证

代码采用 [MIT](LICENSE) 许可证。Qwen3-ASR 模型采用 Apache License 2.0。安装包里的 `Contents/Resources/Licenses/` 附有 VoiceInput 的 MIT 许可证、Qwen3-ASR 的许可证和说明，`Licenses/ThirdParty/` 附有编进 app 的 Swift 库（mlx-swift、mlx-audio-swift、swift-transformers 等）和 MLX 的许可证。

## English

VoiceInput is a menu-bar dictation app for macOS. Speech recognition runs locally with the [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) model on MLX, so your audio stays on your Mac. Each model is downloaded once; a downloaded model works offline.

### Features

- Hold the right Command key, speak, release: the text is pasted at the cursor.
- Command+Shift+L cycles the transcription language between Chinese, English and Swedish (also in the menu).
- The Interface Language menu sets the language of the menu and windows: Follow System (the default), 中文 or English. The menu switches right away, no restart needed. It is separate from the transcription language.
- Mixed Chinese and English in one sentence works.
- Long dictation: double-tap right Command to lock recording on. Speech is split at pauses and pasted at the cursor as you go. Press Return or right Command to finish. Sessions stop automatically after 30 minutes.
- The History menu keeps the last 10 results. Click one to copy it to the clipboard.
- When a recording could not be transcribed, the menu bar and a message at the top of the screen say so, and the recording is not deleted: it goes to `~/Library/Application Support/VoiceInput/Failed Recordings/` (at most 20 files, kept up to 7 days; only recordings VoiceInput put there are ever cleaned up, nothing else in the folder is touched). If even that folder cannot be written (a full disk, say), the message says the recording could not be saved instead of claiming it was. Silence only shows "No speech heard"; it is not a failure.
- If you quit right after releasing right Command, or the app ends unexpectedly, recordings not transcribed yet also go to Failed Recordings: moved at quit where possible, otherwise at the next launch, which says how many.
- While the model loads, after launch or a model switch, a message at the top of the screen says so until it is done; it then says the app is ready, if the permissions are on.
- Pressing right Command before the app can be used shows a message at the top of the screen with the reason: the model is downloading (with the percentage) or loading, the download failed or was cancelled, the disk is full, the model files are damaged, the transcription service stopped, the Microphone permission is missing, or the microphone did not start. If there is something for you to do, the message says where to click.
- The menu also has a microphone picker and Start at Login (the app must be in Applications first).
- Note: each time recording starts, VoiceInput sets the system default input device to the microphone selected in the menu (the built-in microphone by default, if the Mac has one) and leaves it there. This is deliberate: it keeps Bluetooth headphones from being opened for input and dropping into low-quality call mode, so music keeps playing on them. The output device is not changed. A microphone picked in the menu lasts until the app quits; on the next launch it is the built-in microphone again.
- The Speech Model menu switches between two model sizes; see [Choosing a model](#choosing-a-model).

### Requirements

- A Mac with Apple silicon
- macOS 14 or later (only tested on macOS 27 so far; if it does not open, please report it in [Issues](../../issues) with your macOS version)
- Disk space: about 2.5 GB for the 1.7B model or about 1.0 GB for the 0.6B model, depending on which you choose

### Install

1. Download `VoiceInput.app.zip` from [Releases](../../releases).
2. Unzip it, move `VoiceInput.app` to Applications, and open it.
3. On first launch a dialog asks you to choose a speech model (0.6B or 1.7B; see [Choosing a model](#choosing-a-model)). The download starts only after you choose, and a small window shows its progress. Continue in Background closes the window while the download goes on; the download line in the menu-bar menu opens it again. Once the model is downloaded and verified, it is ready. This dialog appears only on a fresh install. There is no dialog when:
   - A model was chosen before: the app uses it. If it is not on this Mac but another complete model is, the app uses that one meanwhile, downloads the chosen one in the background and switches when it is done. With no model on this Mac, it downloads the chosen one.
   - None was chosen, but a complete model is already downloaded on this Mac (in `~/Library/Application Support/VoiceInput/models/`): the app uses that one and downloads nothing. If both are there, it uses the build's default model (1.7B unless built otherwise).
   - The app bundles a model (a `VARIANT=full` build): it uses the bundled one.

VoiceInput normally has no window. Look for the microphone icon in the menu bar.

### Choosing a model

There are two models:

- **Qwen3-ASR 0.6B**: smaller and faster, about 1.0 GB.
- **Qwen3-ASR 1.7B**: larger and more accurate, about 2.5 GB.

On the first launch of a fresh install, a dialog asks you to pick one (0.6B is the first button, so Return picks it), and nothing is downloaded until you do. There is no dialog in a full build with a bundled model, on a Mac that already has a downloaded model, or if a model was chosen before; see [Install](#install). To change it later, click the menu-bar icon and open Speech Model.

A model you have not downloaded yet is marked "download needed". Choosing it starts the download. If the current model works, you keep dictating with it, and the app switches once the new files are downloaded and verified (after any recording, long dictation or transcription still running), with a message at the top of the screen. If the new model cannot be loaded, the app goes back to the previous one. The menu shows which model is in use and which is downloading, with the percentage; no window opens, but clicking the download line opens it. A download that fails because of the network is retried automatically. If you quit during the download, the next launch uses the previous model and resumes the download.

With no usable model yet, a download opens the progress window: Continue in Background only closes the window; Cancel Download stops the download and keeps the part already downloaded, and clicking the download line in the menu resumes it. If a download fails, the window shows why and offers Retry.

If a downloaded model fails to load and its files do not match their checksums, the first menu line says "Model files are damaged, click to download again"; clicking it downloads only the damaged files. If the other model is downloading in the background at that moment, that download is stopped first (its partial files stay) and the repair starts once it has stopped; the menu says so meanwhile. The old model folder stays in place until the new files are downloaded and verified; if putting them in place fails, the old folder is put back.

Choosing the model in use again during a download cancels the switch; choosing another model that is already downloaded switches right away. In both cases the download keeps going in the background (the window still shows its progress, and Cancel Download still works). If a background download is cancelled or fails, the menu keeps a line ("download paused, click to resume" or "download failed, click to view") that resumes it or reopens the window; the model in use is not affected. When it is downloaded and verified, the app does not switch to it: your last choice stays. The model is no longer marked "download needed", the menu bar briefly shows "1.7B is downloaded, switch to it in the menu", and choosing it later switches instantly. If neither model is downloaded yet and you switch to the other one during a download, that download stops; the part already downloaded is kept and resumes the next time you choose that model. Your choice is remembered across launches. You cannot switch to a downloaded model by hand while recording, during long dictation, or while a transcription is still running; wait for it to finish.

Downloaded models stay in `~/Library/Application Support/VoiceInput/models/`, so switching back does not download again. The app has no button to delete a model; to free space, delete the folder of the one you no longer use.

### Permissions

VoiceInput uses two permissions, and both are required:

- **Microphone**: recording.
- **Accessibility**: listening for the right Command hotkey and typing the text at the cursor. Without it nothing gets typed. If this permission is turned off later, the text still goes to the clipboard and a message at the top of the screen tells you to press ⌘V, but that is only a fallback, not the normal way to use the app.

On first launch, after you choose a model (it keeps downloading in the background), a small Permissions window opens. It has one card per permission, saying what it is for and whether it is on, and a progress bar showing how many of the two are on. The app never brings up a system permission prompt by itself at launch; a permission is requested only when you click its Turn On button. For Accessibility that shows the system prompt ("VoiceInput would like to control this Mac…"); click Open System Settings in it to go to the matching page, where VoiceInput is already in the list, and switch it on. If you denied that prompt before, macOS does not show it again; then click Turn On once more a few seconds later and it opens that page in System Settings directly. Some macOS versions do not add VoiceInput to that list by themselves, so about 3 seconds after you click Turn On, if the permission is still off, the card also shows the VoiceInput icon with a line saying to drag it into the list in System Settings if VoiceInput is not there, plus a Show in Finder link that selects the app in Finder. For a microphone permission that was never asked for, it only shows the system's microphone prompt; System Settings opens only if it was denied before. If the download window is open too, the Permissions window sits above it so neither covers the other.

On every later launch, the window opens again while either one is missing, and the menu lists the missing ones. The window updates by itself: once both are on, its heading changes to "Ready to go" with a reminder of how to use it, both cards show "✓ On", the progress bar is full and an OK button appears below it; it closes itself about 5 seconds later. It stays open while the pointer is over it and closes 2 seconds after the pointer leaves; OK closes it at once. You can close it at any time; clicking a missing-permission line in the menu opens it again, and the menu also has a shortcut for each permission that works like Turn On.

You do not need to reopen the app after turning a permission on, or to go looking for its window: each time one is turned on, the VoiceInput Permissions window comes back to the front (once, when the switch turns on, not over and over; if you closed it, it comes back only when another permission turns on), and once both are on it shows "Ready to go". Once Accessibility is on, VoiceInput tries to start the hotkey right away; if the running app still cannot use it, VoiceInput restarts itself once (it waits until any recording or transcription has finished). After the restart the Permissions window opens again in front, showing "Ready to go" if both are on and closing itself about 5 seconds later, and the menu bar briefly shows "Permissions active".

### Build from source

You need Xcode's Swift 6.4 or later (check with `swift --version`; mlx-swift and mlx-audio-swift need Swift tools 6.3, and the swift-collections they pull in needs 6.4). Speech recognition uses [MLX Swift](https://github.com/ml-explore/mlx-swift) and [mlx-audio-swift](https://github.com/Blaizzy/mlx-audio-swift); the app contains no Python. It runs in a separate child process: the app starts its own executable as `VoiceInput --vi-worker <model dir>` and exchanges one JSON line per request over pipes. The menu-bar process never touches MLX, so a crash or hang in recognition ends only that process (a hung one is killed); recording and the hotkey survive, and the worker is started again (at most once in two minutes). The menu bar says it is restarting, and says "restarted, hold Right ⌘ to speak" only once the new worker has loaded the model. If long dictation is running when the worker ends, that session ends: what was recorded but not transcribed (the last part included) goes to Failed Recordings, and a message says the session ended and that a notice will follow once the service is back. When the app goes away (quit, or killed), the worker exits right away too, even while it is loading the model or in the middle of a transcription.

There are two kinds of time limit. A request someone waits for may take 60 s plus its audio length; past that the worker counts as stuck and is killed and restarted. A long-dictation segment nobody waits for any more (finishing took too long, or the user gave up) may keep the worker busy at most 5 s longer; then the worker is replaced by a fresh one and requests queued behind that segment go to the new one instead of failing. How long a long-dictation session waits for its results when it finishes is separate: 30 s per segment, at most 120 s.

```bash
VARIANT=lite bash native/make_standalone.sh
```

You also need Xcode's Metal Toolchain, a separate download; without it the build script stops and prints the install command, `xcodebuild -downloadComponent MetalToolchain`. Every time an app is packed, `native/tools/build_metallib.sh` compiles the Metal kernels, `mlx.metallib`, from the `.metal` sources mlx-swift ships (deployment target macOS 14.0, a few seconds), so they always match the MLX compiled into the app. Swift runtime libraries that older macOS versions lack (currently `libswiftCompatibilitySpan.dylib`) are copied from the selected Xcode into `Contents/Frameworks` by `native/tools/embed_swift_libs.sh`. The first build downloads the Swift dependencies and compiles MLX, which takes a few minutes.

The result is `dist/lite/VoiceInput.app` and `dist/lite/VoiceInput.app.zip`. This build has no model inside and downloads it on first launch. `bash native/verify_standalone.sh dist/lite/VoiceInput.app some.wav` checks the bundle and does one real transcription with the app's own executable (no UI). Before publishing, run `bash native/verify_standalone.sh --release dist/lite/VoiceInput.app`: it makes Chinese and English speech with text-to-speech, starts and stops a recognition worker, switches models while the first is still loading, then transcribes and requires the expected words; the signature check cannot be skipped. A lite build uses the models in the checkout's `models/`. Both checks compile `mlx.metallib` again from the sources and require the packed one to be byte-identical, so an older build fails after an Xcode or Metal Toolchain update; pack it again.

Development build: `bash native/make_app.sh` makes `native/VoiceInput.app`, which uses the model in the checkout's `models/Qwen3-ASR-1.7B-MLX-8bit` (or the directory in `VOICEINPUT_MODEL_DIR`).

To help recognition with words it gets wrong (names, brands, jargon), give it a vocabulary hint: `defaults write io.github.ktiskatee.voiceinput VIVocabulary -array word1 word2`. It applies from the next transcription. Without it there is no hint.

Builds use an ad-hoc signature by default, so macOS may ask for permissions again after each rebuild. See [cert/README.md](cert/README.md) to avoid that.

The app icon is drawn from `icon/VoiceInput.svg`. After changing it, run `.venv/bin/python icon/make_icon.py` to regenerate `VoiceInput.icns` at the repo root (needs macOS 14 or later).

Run the tests (Python is only used for tests and the icon script; the Python transcriber in `voiceinput/` is kept as a reference, and a slow test checks that Swift and Python transcribe the same text):

```bash
uv venv --python 3.12 --managed-python .venv
uv pip sync --python .venv/bin/python --require-hashes requirements.lock
.venv/bin/python -m pytest -q -m "not slow"
```

For the slow tests, first `bash native/tools/build_metallib.sh`, `bash native/tools/swift_build.sh --product VoiceInput` and `bash native/tools/swift_build.sh --product vi-transcribe` (the same script and flags, so MLX is not compiled again; if the flags cannot be made the script fails instead of building without them), point `VOICEINPUT_MODEL_DIR` at a model directory, then run `.venv/bin/python -m pytest -q -m slow`.

### License

The code is under the [MIT License](LICENSE). The Qwen3-ASR model is under the Apache License 2.0. The app includes VoiceInput's MIT license and the model's license and notice at `Contents/Resources/Licenses/`, and the licenses of the Swift libraries compiled into it (mlx-swift, mlx-audio-swift, swift-transformers and others) and of MLX at `Licenses/ThirdParty/`.
