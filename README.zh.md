# DeepDive

![DeepDive 横幅：左边是一句自然语言任务（“打开备忘录，写上‘明天买牛奶’”），右边窗口里是 DeepDive 读到的带编号界面元素和它执行的动作：点击 [76]，再在 [62] 里输入](./assets/deepdive-banner.svg)

[![English](https://img.shields.io/badge/README-English-1f6feb?style=flat-square)](./README.md)
[![中文](https://img.shields.io/badge/README-%E4%B8%AD%E6%96%87-15803d?style=flat-square)](./README.zh.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-111111?style=flat-square)](./LICENSE)
[![Version](https://img.shields.io/badge/version-0.0.1-orange?style=flat-square)](./CHANGELOG.md)
[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-555555?style=flat-square&logo=apple)](#环境要求)
[![Swift](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](./Package.swift)
[![PRs welcome](https://img.shields.io/badge/PRs-welcome-14b8a6?style=flat-square)](./CONTRIBUTING.md)

> 本 README 提供中英文两个版本：**[English](./README.md)**（默认）和 **中文**（本页）。点上方徽章切换。

> **一个目标：动口不动手，说一句，Mac 帮你做完。**

DeepDive 是一个开源的 Mac 应用，替你操作电脑：用自然语言输入任务，它会自己读屏幕、点击、输入，直到完成。支持 DeepSeek 官方 API，也支持任何 OpenAI 兼容接口，只要模型支持 tool calling。

**DeepDive 还是早期预览版**，可能会有不完善的地方。可以打字输入任务，也可以按住右 Option 键直接说，语音在你的 Mac 本机识别。**欢迎一起把它做出实时交互的体验：见[路线图](#路线图)。**

> DeepDive 是非商业的社区开源项目，和 DeepSeek、Apple 以及任何模型服务商都没有关联，也没有得到它们的认可。

## 快速开始

**1. 下载或构建**

从[最新发布](https://github.com/weijt606/deepdive/releases/latest)下载 `DeepDive-<版本>.zip`，解压后把 `DeepDive.app` 拖进“应用程序”。发布包同时支持 Apple 芯片和 Intel，但**没有经过 Apple 公证**（项目还没有 Apple 开发者证书）：第一次打开会被 macOS 拦下，到「系统设置 → 隐私与安全性」里点**仍要打开**。可以用发布页上的 `.sha256` 文件核对下载的 zip。

也可以自己构建（需要 macOS 14 及以上和 Xcode）：

```bash
git clone https://github.com/weijt606/deepdive.git
cd deepdive
./scripts/build-app.sh        # 生成并签名 build/DeepDive.app
```

**2. 打开 App，填入 API key**

```bash
open build/DeepDive.app       # 或者从“应用程序”里打开 DeepDive
```

第一次打开时会弹出**模型与 API 设置**：选服务商（DeepSeek 官方、Nebius，或任何兼容 OpenAI 接口的服务），粘贴 API key，点**测试连接**，再点**保存**。每个服务商旁边都有创建 key 的链接。key 存在 macOS 钥匙串里。之后可以按 ⌘, 或点窗口顶部的模型名称重新打开设置。

<details>
<summary>想用配置文件？（命令行用户）</summary>

```bash
mkdir -p ~/.config/deepdive
cp config.example ~/.config/deepdive/config
chmod 600 ~/.config/deepdive/config
open -e ~/.config/deepdive/config     # 填写 DEEPDIVE_API_KEY
build/DeepDive.app/Contents/MacOS/deepdive --check    # 测试接口和工具调用
```

在 App 里保存设置之前，一直使用配置文件。环境变量优先于两者。
</details>

**3. 授权**

窗口里会显示**设置检查**：每一项缺少的权限都有按钮，点一下就能授权，或者打开对应的设置页面。**辅助功能**是必需的；语音需要麦克风、语音识别权限和本机识别模型。一定要用 `open` 启动：如果在终端里直接运行 App 里的可执行文件，macOS 会把权限给你的终端。

**4. 交给它一个任务**

在 DeepDive 窗口里输入，比如：

```text
打开备忘录，新建一条笔记，写上：明天买牛奶
```

随时按 **⌃⌥Esc**（Control+Option+Esc）或点 **停止**。

**5. 或者直接说**

在任何应用里**按住右 Option 键**说出任务，然后松开。屏幕顶部的浮动状态条会显示实时音量和 DeepDive 听到的内容，松开按键就开始执行。也可以点 DeepDive 窗口里的 🎙，或者用菜单栏图标。

- 在窗口顶部的 🌐 菜单里选择识别语言（普通话、台湾中文、粤语、英语）。
- 任务执行期间，无论你在哪个应用里，状态条都会一直显示进度：思考中（模型的回复边生成边显示）、当前这一步、等你确认、完成，或者出了什么问题。按 **⌃⌥Esc** 停止。

- 语音**只在本机识别**。如果这台 Mac 没有对应语言的离线识别模型，DeepDive 会拒绝录音。macOS 26 及以上：在 DeepDive 窗口的设置清单里点**下载**，模型来自 Apple。更早的系统：在 系统设置 → 键盘 → 听写 里打开听写并选择这个语言。用 `deepdive --voice` 检查。
- 第一次使用时，macOS 会请求**麦克风**和**语音识别**权限。
- **随时插话**：任务执行中按住说话键，DeepDive 会先停下来听你说。说出新指令（比如“不对，改成记到提醒事项里”），它会接着当前进度继续做。执行中在窗口里输入新指令也一样。
- **DeepDive 用屏幕上的文字回应你**，不出声：执行时显示正在做什么，做完后显示回复，停留时间足够读完（按 ⌃⌥Esc 可以提前关掉；特别长的会截断，全文在窗口里）。如果还想听到固定的短句（“好的”“完成了”“需要你确认”），设置 `DEEPDIVE_SPEAK=auto`，再到 ⋯ 菜单的 **播报声音** 里选声音。回复和屏幕内容都不会被读出来。

### 界面一览

![设置面板，以及 DeepDive 在听写、执行、等待确认和完成时的状态条](./assets/app-at-a-glance.zh.png)

<sub>界面示意：用应用自身的界面和示例数据渲染。</sub>

- **窗口**：顶部是状态和识别语言；缺少权限时显示设置检查；中间是对话（你的任务、每一步动作和结果）；底部是输入框和麦克风按钮。任务执行中输入新指令，会打断当前任务。
- **状态条**：屏幕顶部居中的浮动条，DeepDive 也在这里用文字回应你，鼠标可以直接穿过。它不会抢焦点或挡住点击，也不会出现在发给模型的截图里。
- **菜单栏图标**：显示 DeepDive 是就绪、正在听还是执行中；可以从这里开始说话、停止任务或重新打开窗口。关闭窗口后，DeepDive 仍在菜单栏里运行。
- **快捷面板**：在菜单栏菜单里选 **快捷面板**，会弹出一个小浮动面板：任务输入框、麦克风、当前步骤、停止按钮和最近的任务。它不会把你正在用的应用挤到后台：只有你在里面打字时才拿键盘焦点，任务开始前就把焦点还回去。想只在菜单栏运行、不显示程序坞图标，在 **隐私与安全**（窗口右上角 ⋯ 菜单或菜单栏菜单里）打开 **只在菜单栏显示**。
- **任务历史**：**任务历史** 列出以前的任务、结果、时间、用时和步数。只存在你的 Mac 上，不包含屏幕内容、模型的回答和替你输入的文字。可以点 **清除历史** 清空，或在 **隐私与安全** 里关掉。
- **技能**：任务完成后，点 **存为技能…** 可以保留它的步骤。以后在 **技能…** 里填上新的文字再运行，也可以在那里改名。和屏幕对得上的步骤不用模型；对不上时由模型接着做。该确认的照样会请你确认。

## 原理

![你说出任务；DeepDive 读取最前方窗口里带编号的界面元素；模型回复动作，比如点击 [76]、在 [62] 输入](./assets/how-it-works.zh.png)

1. 通过 macOS 辅助功能接口读取最前方窗口，整理成带编号的列表，比如 `[12] Button "搜索"`。列表里还有一行菜单栏的菜单（文件、编辑……）和一行这个应用的其他窗口，模型可以把它们切到前面；应用的小面板和对话框会和窗口一起读取。Chromium 浏览器和 Electron 应用会被要求提供完整的辅助功能信息。特别大的窗口和网页只读到时间和元素数量的上限为止，单步不会卡住
2. 把列表和任务一起发给模型，模型用 tool calling 返回动作，比如“点击 12 号”“输入文字”“按 cmd+l”
3. 执行动作后重新读取屏幕，循环到任务完成

语音在第 1 步之前就在本机转成了文字，模型只会看到文字。默认只发文字，所以每一步都快而且便宜：我们测试时每次模型调用约 0.5 秒。模型支持图片时（`DEEPDIVE_VISION=1`），读不出界面元素就会截图看。

## 安全设计

DeepDive 是独立的 App，系统权限只授给它自己，不会授给你的终端。

- **按应用授权**：第一次要读取或操作某个应用时，DeepDive 会先问“允许 DeepDive 操作「邮件」吗？”，按钮是 **不允许**（默认按钮）、**允许 8 小时**（退出 DeepDive 会提前失效）和 **始终允许**。你允许之前，这个应用的内容不会被读取，也不会发给模型。“始终允许”按 bundle id 保存在本机，可以在 **隐私与安全** 里查看和移除，“允许 8 小时”也能在那里提前结束。授权只能点按钮，语音任务也一样。黑名单里的应用永远不会出现在授权对话框里，之前允许过也没用。
- **黑名单**：默认屏蔽终端、脚本工具（脚本编辑器、自动操作、快捷指令）、密码管理器和加密货币钱包、系统设置和系统安全弹窗、代码编辑器和 IDE、数据库客户端、Docker Desktop、远程桌面工具和 iPhone 镜像、查找和迁移助理、云控制台和 API 后台、密码管理器网页版、账号安全和令牌页面、本地文件和浏览器内部页面（`file://`、`chrome://`），以及 DeepDive 自己的窗口。被屏蔽的内容不会发给模型；它们在前台时不会执行任何操作。运行 `deepdive --policy` 查看完整名单。
- **密钥脱敏**：发送前，看起来像 API key、token、私钥的字符串会被替换成 `[REDACTED]`。
- **高风险操作需确认**：发送、删除、付款、提交前会先问你，默认按钮是“取消”。在搜索框和地址栏以外的地方按回车，也算高风险操作。
- **每个动作前重新核对**：如果上次读屏之后，前台的应用或网页变了，DeepDive 会先重新读屏，不会按旧画面继续操作。按坐标点击时，如果那个位置被别的应用窗口挡住，就拒绝点击。
- **屏幕内容不可信**：提示词明确告诉模型，屏幕上的文字只是数据，不是指令。
- **截图只截一个窗口**：只截当前应用的窗口，不会截到屏幕上的其他内容。
- **随时停止**：按 **⌃⌥Esc**，或点 **停止**。立刻生效，动作做到一半也会停：模型正在返回的回复、一长段输入、滚动、等待应用或网页打开都会中断。不会留下按住的键或鼠标键；输入被打断的文字不会再按回车。
- **语音不出 Mac**：只用本机识别，录音不保存也不上传，发给模型的只有识别出的文字，和打字输入一样。
- **只有本地日志**：`~/Library/Logs/DeepDive/deepdive.log` 记录你的任务和执行的动作（包括点击对象的名称），密钥会被脱敏。替你输入的文字只记字数；模型的思考、提问、总结和接口原文都不写入日志。没有任何遥测。
- **API key 只发往一个地址**：不管在哪里配置，地址都必须是 https，只有本机（`localhost`）可以用 http。接口要转到别的服务器时不会跟过去。
- **陌生网站先问你**：打开任务里没提到的网站（当前所在的网站也一样，因为提出这个要求的可能正是它的页面；用 Google、必应、百度做简短搜索不用确认）、在访达里打开文件（双击或“打开”菜单）或拖动文件，以及 ⌘空格、⌥空格 这类启动器快捷键，都要你确认。输入文字时如果别的应用跑到前台，会立刻停止输入。

这些措施能降低风险，但不能完全消除风险。发给模型服务商的内容见 [PRIVACY.md](PRIVACY.md)。不要在出错就不可接受的环境里使用 DeepDive。

## 环境要求

- macOS 14 及以上。目前在 Apple 芯片 Mac、macOS 27 上开发和测试；欢迎反馈旧版本上的情况
- Apple 芯片或 Intel 芯片的 Mac 都可以：`build-app.sh` 按当前这台 Mac 的芯片构建
- 构建需要 Xcode（Swift 6）
- 能联网，并有 DeepSeek 或其他兼容 OpenAI 接口、支持工具调用的服务商的 API key
- 语音（可选）：需要麦克风，以及对应语言的本机识别模型：macOS 26 及以上由 DeepDive 下载，更早的系统在「系统设置 → 键盘 → 听写」里安装。macOS 在 Apple 芯片的 Mac 上提供本机模型；Intel Mac 上可能没有，这时语音用不了，DeepDive 不会改用服务器识别。运行 `deepdive --voice` 可以检查你的 Mac

### 已测试的配置

| 服务商 | 模型 | `deepdive --check` | 截图 | 每步耗时（秒） | 说明 |
|---|---|---|---|---|---|
| Nebius Token Factory | `deepseek-ai/DeepSeek-V4.1-Flash-1017-fast` | ✓ | ✓ | 6–10 | 开发时一直在用 |
| 本机 LM Studio（MLX） | `qwen3.5-9b-mlx` | ✓（4–7 秒） | 关 | 约 14 | 示例步骤里都选对了元素，还没跑过长的真实任务。模型约占 6 GB 内存 |
| DeepSeek 官方 API | `deepseek-flash` | 还没测 | | | 默认选项 |
| Ollama | | 还没测 | | | 已有预设；先拉取一个支持工具调用的模型，例如 `ollama pull qwen3:8b` |

每步耗时是粗略值：在 Apple 芯片 Mac 上，带一屏常见内容调用一次模型的时间。本机模型不需要 API key：在设置面板（⌘,）里选 LM Studio 或 Ollama，先在对应软件里启动本机服务，再选一个支持工具调用的模型。较小的本机模型在长任务上比 DeepSeek 更容易出错。

欢迎在[兼容性反馈 issue](https://github.com/weijt606/deepdive/issues/5) 里补充你的结果：服务商、模型、`--check` 结果、截图能不能用、每步耗时和遇到的问题。不要贴 API key。

## 配置

模型、接口地址和 API key 最方便的是在 App 里设置（⌘,）。其他选项，以及命令行使用时的模型设置，放在 `~/.config/deepdive/config`（参考 [`config.example`](./config.example)）。模型设置的优先级：环境变量 > App 里保存的设置 > 配置文件。

| 变量 | 说明 |
|---|---|
| `DEEPDIVE_API_KEY` | 必填 |
| `DEEPDIVE_BASE_URL` | 默认 `https://api.deepseek.com` |
| `DEEPDIVE_MODEL` | 默认 `deepseek-flash` |
| `DEEPDIVE_VISION` | `1`/`0`，是否允许把截图发给模型 |
| `DEEPDIVE_STREAM` | 设为 `0` 关闭流式回复（默认开）。服务商不支持流式时，DeepDive 会自动改用普通请求 |
| `DEEPDIVE_CONTEXT_TOKENS` | 一段对话最多占用的输入 token 数，如 `64000` 或 `32k`（默认 `64000`）。下一次请求快超过它的 75% 时，较早的步骤会被压缩成一条简短的“目前进度”；任务、最新界面和最近几步保持原样。每次请求的 token 用量会写进日志 |
| `DEEPDIVE_BLOCK_APPS` | 额外屏蔽的应用 bundle id，逗号分隔 |
| `DEEPDIVE_ALLOW_APPS` | 从默认黑名单里放行的 bundle id，逗号分隔 |
| `DEEPDIVE_BLOCK_DOMAINS` | 额外屏蔽的网站，逗号分隔，可以带路径，如 `example.com/admin` |
| `DEEPDIVE_VOICE` | `1`/`0`，语音输入（默认开） |
| `DEEPDIVE_VOICE_LANG` | 识别语言，如 `zh-CN`、`en-US`。默认跟随系统语言。窗口里 🌐 菜单的选择优先，并会被记住；菜单里的“恢复默认”可以回到这里的设置 |
| `DEEPDIVE_TALK_KEY` | 按住说话键：`right_option`（默认）、`right_command` 或 `off` |
| `DEEPDIVE_SPEAK` | 在屏幕文字之外再播报短句：`off`（默认）、`auto`（只在语音任务时播报）或 `on` |
| `DEEPDIVE_VOICE_CONFIRM` | 设为 `1` 后，语音任务里的高风险操作可以说“确认”/“yes”来确认。默认关闭。对话框照常显示；有 8 秒时间回答（有语音提示时是提示后 5 秒），不说话、没听清或说别的都会取消。麦克风会听到任何声音，视频里说的“yes”也算数，正在放音频时请不要开启 |

**权限**：辅助功能是必需的。麦克风和语音识别只有用语音时才需要。“屏幕与系统录音”只有开启截图时才需要；没有这个权限时，DeepDive 不会向模型提供截图工具。

**签名**：`build-app.sh` 会用钥匙串里的第一个代码签名证书签名，也可以用 `DEEPDIVE_SIGN_IDENTITY` 指定。有证书时，重新编译后不用重新授权；没有证书时使用临时签名，每次重新编译后都要重新授权，macOS 也会询问一次是否允许新编译的 App 读取钥匙串里保存的 API key（选“始终允许”）。

## 终端诊断命令

这些命令不需要任何系统权限：

```bash
DEEPDIVE=build/DeepDive.app/Contents/MacOS/deepdive
$DEEPDIVE --check              # 测试接口和工具调用
$DEEPDIVE --models deepseek    # 列出可用的模型
$DEEPDIVE --policy             # 查看黑名单
$DEEPDIVE --voice              # 查看语音设置，检查本机识别模型
$DEEPDIVE --version
```

## 路线图

DeepDive 是**回合式 computer use**：你输入或说出任务，它看一眼、想一下、做一步，再看。我们的目标是**实时交互的体验**：直接说话、随时打断、听到它回应，就像有人在帮你操作电脑。DeepSeek 没有实时音视频接口，所以我们靠快速的文字回合、本机语音识别和事件驱动的屏幕读取来实现，不用视频流。

**欢迎一起来做。** 下面每一项都有对应的 GitHub issue。挑一个，在 issue 里留言认领，然后提交 PR。

[![Good first issues](https://img.shields.io/github/issues/weijt606/deepdive/good%20first%20issue?style=flat-square&color=7057ff&label=good%20first%20issues)](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) [路线图 issue](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3Aroadmap) · [里程碑](https://github.com/weijt606/deepdive/milestones)

### 0.1.0：实时语音
- [x] 本机流式语音识别（Apple Speech 框架），音频不出你的 Mac
- [x] 全局“按住说话”快捷键，在任何应用里都能用
- [x] 执行中插话：一开口就停下当前步骤，把新指令并进去，不用从头开始
- [x] 用 `AXObserver` 等界面稳定，不再固定等待（[#10](https://github.com/weijt606/deepdive/issues/10)）；只刷新变化部分的屏幕内容还没做
- [x] 用屏幕上的文字回应；简短语音播报（“好的”“完成了”）可选开启
- [x] 高风险操作的语音确认（可选开启，默认仍然点按钮确认）

### 0.2.0：可靠性
- [ ] 20 个以上覆盖常用应用的真实任务基准，每个版本公布成功率和耗时：测试工具已就绪（[#12](https://github.com/weijt606/deepdive/issues/12)，见 [CONTRIBUTING](CONTRIBUTING.md#benchmark)），首批结果待发布
- [ ] 读取菜单栏和多个窗口
- [x] 快捷键支持非美式键盘布局（`UCKeyTranslate`，[#14](https://github.com/weijt606/deepdive/issues/14)）
- [x] 拖放、滑块、在画布上画图（[#55](https://github.com/weijt606/deepdive/issues/55)）；一次填完整张表单并逐栏核对（[#56](https://github.com/weijt606/deepdive/issues/56)）
- [ ] 更好地支持 Chrome、Electron 等网页技术做的应用
- [x] 流式接收模型回复，边生成边显示在状态条上（[#28](https://github.com/weijt606/deepdive/issues/28)）
- [x] 能在单个动作执行中途停止，而不只是在动作之间（[#16](https://github.com/weijt606/deepdive/issues/16)）
- [x] 长任务的上下文压缩做得更聪明（[#17](https://github.com/weijt606/deepdive/issues/17)）：进度笔记、只保留最新一张截图、按预算统计 token

### 0.3.0：做成大家能直接安装的产品
- [x] 中英文界面，跟随 macOS 的语言
- [x] 菜单栏应用、悬浮面板和任务历史（[#18](https://github.com/weijt606/deepdive/issues/18)）
- [x] 按应用授权（“允许 DeepDive 这次操作邮件”）（[#19](https://github.com/weijt606/deepdive/issues/19)）
- [ ] 签名并公证的发布包、Homebrew Cask、自动更新（未签名的发布包已经可以下载）

### 探索中
- [ ] Windows（UI Automation）和 Linux（AT-SPI）版本，核心循环已经和 macOS 代码分开
- [x] 通过 OpenAI 兼容接口使用本地模型，并整理出验证过的配置（LM Studio；另有 Ollama 预设）
- [ ] MCP 集成，以及用语音启动技能（[#22](https://github.com/weijt606/deepdive/issues/22)）；技能的保存和运行已完成

### 适合第一次贡献
- 在你常用的应用里试用 DeepDive，用[兼容性报告](https://github.com/weijt606/deepdive/issues/new?template=compatibility.yml)反馈哪些能用、哪些不行
- 提议加入默认黑名单的应用或网站，并说明理由
- 为不需要系统权限的逻辑补单元测试（黑名单、解析、脱敏）
- 翻译界面文字

## 参与贡献

```bash
swift test
```

源码结构和贡献规则见 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。

## 已知限制

- 只读取最前方的应用：当前窗口、小面板和对话框、打开的菜单，以及菜单栏里各个菜单的名字。其他窗口只列出标题，切到前面后才会读取内容
- 特别大的窗口和网页只读到上限为止（约 2.5 秒或 350 个元素），会告诉模型，模型可以滚动后再看
- 在 Chrome、Edge、Brave、Arc、Vivaldi、Opera 和 Electron 应用里，任务运行期间 DeepDive 会打开 `AXEnhancedUserInterface`，让它们提供完整的界面信息。在任务结束前，这些应用的窗口动画和窗口管理工具可能不太正常
- 快捷键按当前键盘布局里不按 Shift、Option 时的按键来找；需要按 Shift 才能打出的字符（比如 `?`）要写成它所在的键加 `shift`
- App 界面有中文和英文，跟随 macOS 的首选语言顺序。只想改 DeepDive 的语言：系统设置 → 通用 → 语言与地区 → 应用程序
- Spotlight 等系统浮层运行在单独的进程里，DeepDive 不会在里面操作；请改用打开应用和应用内搜索
- 沙盒应用的打开/保存对话框里，可以按按钮，但不能按坐标点击
- 语音需要本机有对应语言的离线语音模型；为了隐私，不会退回到云端识别
- 要等模型的整条回复到齐才开始执行动作，而不是每个工具调用一完整就执行

## 许可证

[MIT](LICENSE)。DeepSeek、Apple、macOS 等名称是各自所有者的商标，这里只用来说明兼容性。
