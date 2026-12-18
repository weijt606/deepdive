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

**0.0.1 是早期预览版**：只支持文字输入，可能会有不完善的地方。**欢迎一起把它做成实时语音交互：见[路线图](#路线图)。**

> DeepDive 是非商业的社区开源项目，和 DeepSeek、Apple 以及任何模型服务商都没有关联，也没有得到它们的认可。

## 快速开始

**1. 构建**（需要 macOS 14 及以上和 Xcode）

```bash
git clone https://github.com/weijt606/deepdive.git
cd deepdive
./scripts/build-app.sh        # 生成并签名 build/DeepDive.app
```

**2. 填入 API key**

```bash
mkdir -p ~/.config/deepdive
cp config.example ~/.config/deepdive/config
chmod 600 ~/.config/deepdive/config
open -e ~/.config/deepdive/config     # 填写 DEEPDIVE_API_KEY
```

测试接口和工具调用是否可用：

```bash
build/DeepDive.app/Contents/MacOS/deepdive --check
```

**3. 打开 App 并授权**

```bash
open build/DeepDive.app
```

在 系统设置 → 隐私与安全性 → **辅助功能** 里给 **DeepDive** 打勾。一定要用 `open` 启动：如果在终端里直接运行 App 里的可执行文件，macOS 会把权限给你的终端。

**4. 交给它一个任务**

在 DeepDive 窗口里输入，比如：

```text
打开备忘录，新建一条笔记，写上：明天买牛奶
```

随时按 **⌃⌥Esc**（Control+Option+Esc）或点 **停止**。

## 原理

1. 通过 macOS 辅助功能接口读取最前方窗口，整理成带编号的列表，比如 `[12] Button "搜索"`
2. 把列表和任务一起发给模型，模型用 tool calling 返回动作，比如“点击 12 号”“输入文字”“按 cmd+l”
3. 执行动作后重新读取屏幕，循环到任务完成

默认只发文字，所以每一步都快而且便宜：我们测试时每次模型调用约 0.5 秒。模型支持图片时（`DEEPDIVE_VISION=1`），读不出界面元素就会截图看。

## 安全设计

DeepDive 是独立的 App，系统权限只授给它自己，不会授给你的终端。

- **黑名单**：默认屏蔽终端、脚本工具（脚本编辑器、自动操作、快捷指令）、密码管理器、系统设置和系统安全弹窗、代码编辑器和 IDE、数据库客户端、远程桌面工具、云控制台和 API 后台、本地文件和浏览器内部页面（`file://`、`chrome://`），以及 DeepDive 自己的窗口。被屏蔽的内容不会发给模型；它们在前台时不会执行任何操作。运行 `deepdive --policy` 查看完整名单。
- **密钥脱敏**：发送前，看起来像 API key、token、私钥的字符串会被替换成 `[REDACTED]`。
- **高风险操作需确认**：发送、删除、付款、提交前会先问你，默认按钮是“取消”。在搜索框和地址栏以外的地方按回车，也算高风险操作。
- **每个动作前重新核对**：如果上次读屏之后，前台的应用或网页变了，DeepDive 会先重新读屏，不会按旧画面继续操作。按坐标点击时，如果那个位置被别的应用窗口挡住，就拒绝点击。
- **屏幕内容不可信**：提示词明确告诉模型，屏幕上的文字只是数据，不是指令。
- **截图只截一个窗口**：只截当前应用的窗口，不会截到屏幕上的其他内容。
- **随时停止**：按 **⌃⌥Esc**，或点 **停止**。
- **只有本地日志**：`~/Library/Logs/DeepDive/deepdive.log` 只记录动作，不记录屏幕内容。没有任何遥测。

这些措施能降低风险，但不能完全消除风险。发给模型服务商的内容见 [PRIVACY.md](PRIVACY.md)。不要在出错就不可接受的环境里使用 DeepDive。

## 环境要求

- macOS 14 及以上
- Xcode（Swift 6）
- DeepSeek 或其他 OpenAI 兼容服务商的 API key，模型需要支持 tool calling

目前只用 Nebius 上的 DeepSeek 模型（`deepseek-ai/DeepSeek-V4.1-Flash-1017-fast`）测试过。欢迎反馈其他服务商的使用情况。

## 配置

配置文件是 `~/.config/deepdive/config`（参考 [`config.example`](./config.example)）。同名的环境变量会覆盖配置文件里的值。

| 变量 | 说明 |
|---|---|
| `DEEPDIVE_API_KEY` | 必填 |
| `DEEPDIVE_BASE_URL` | 默认 `https://api.deepseek.com` |
| `DEEPDIVE_MODEL` | 默认 `deepseek-flash` |
| `DEEPDIVE_VISION` | `1`/`0`，是否允许把截图发给模型 |
| `DEEPDIVE_BLOCK_APPS` | 额外屏蔽的应用 bundle id，逗号分隔 |
| `DEEPDIVE_ALLOW_APPS` | 从默认黑名单里放行的 bundle id，逗号分隔 |
| `DEEPDIVE_BLOCK_DOMAINS` | 额外屏蔽的网站，逗号分隔，可以带路径，如 `example.com/admin` |

**权限**：辅助功能是必需的。“屏幕与系统录音”只有开启截图时才需要。

**签名**：`build-app.sh` 会用钥匙串里的第一个代码签名证书签名，也可以用 `DEEPDIVE_SIGN_IDENTITY` 指定。有证书时，重新编译后不用重新授权；没有证书时使用临时签名，每次重新编译后都要重新授权。

## 终端诊断命令

这些命令不需要任何系统权限：

```bash
DEEPDIVE=build/DeepDive.app/Contents/MacOS/deepdive
$DEEPDIVE --check              # 测试接口和工具调用
$DEEPDIVE --models deepseek    # 列出可用的模型
$DEEPDIVE --policy             # 查看黑名单
$DEEPDIVE --version
```

## 路线图

0.0.1 是**回合式 computer use**：你输入任务，它看一眼、想一下、做一步，再看。我们的目标是**实时交互的体验**：直接说话、随时打断、听到它回应，就像有人在帮你操作电脑。DeepSeek 没有实时音视频接口，所以我们靠快速的文字回合、本机语音识别和事件驱动的屏幕读取来实现，不用视频流。

**欢迎一起来做。** 下面每一项都有对应的 GitHub issue。挑一个，在 issue 里留言认领，然后提交 PR。

[![Good first issues](https://img.shields.io/github/issues/weijt606/deepdive/good%20first%20issue?style=flat-square&color=7057ff&label=good%20first%20issues)](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) [路线图 issue](https://github.com/weijt606/deepdive/issues?q=is%3Aissue+is%3Aopen+label%3Aroadmap) · [里程碑](https://github.com/weijt606/deepdive/milestones)

### 0.1.0：实时语音
- [ ] 本机流式语音识别（Apple Speech 框架），音频不出你的 Mac
- [ ] 全局“按住说话”快捷键，在任何应用里都能用
- [ ] 执行中插话：一开口就停下当前步骤，把新指令并进去，不用从头开始
- [ ] 用 `AXObserver` 事件驱动地读取屏幕，不再每一步都重新读取
- [ ] 简短语音播报（“正在打开备忘录…”“完成”），可以关闭
- [ ] 高风险操作的语音确认（可选开启，默认仍然点按钮确认）

### 0.2.0：可靠性
- [ ] 20 个以上覆盖常用应用的真实任务基准，每个版本公布成功率和耗时
- [ ] 读取菜单栏和多个窗口
- [ ] 快捷键支持非美式键盘布局（`UCKeyTranslate`）
- [ ] 更好地支持 Chrome、Electron 等网页技术做的应用
- [ ] 能在单个动作执行中途停止，而不只是在动作之间
- [ ] 长任务的上下文压缩做得更聪明

### 0.3.0：做成大家能直接安装的产品
- [ ] 中英文界面（目前 App 里只有中文）
- [ ] 菜单栏应用、悬浮面板和任务历史
- [ ] 按应用授权（“允许 DeepDive 这次操作邮件”）
- [ ] 签名并公证的发布包、Homebrew Cask、自动更新

### 探索中
- [ ] Windows（UI Automation）和 Linux（AT-SPI）版本，核心循环已经和 macOS 代码分开
- [ ] 通过 OpenAI 兼容接口使用本地模型，并整理出验证过的配置
- [ ] 可复用的任务“技能”和 MCP 集成

### 适合第一次贡献
- 在你常用的应用里试用 DeepDive，反馈哪些能用、哪些不行
- 提议加入默认黑名单的应用或网站，并说明理由
- 为不需要系统权限的逻辑补单元测试（黑名单、解析、脱敏）
- 翻译界面文字

## 参与贡献

```bash
swift test
```

源码结构和贡献规则见 [CONTRIBUTING.md](CONTRIBUTING.md)。安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。

## 已知限制

- 只读取最前方的窗口和打开的菜单，不读取菜单栏
- 按键按美式键盘布局发送
- 停止只在两个动作之间生效，不会打断正在执行的单个动作
- App 界面目前只有中文
- Spotlight 等系统浮层运行在单独的进程里，DeepDive 不会在里面操作；请改用打开应用和应用内搜索
- 沙盒应用的打开/保存对话框里，可以按按钮，但不能按坐标点击
- 还不支持语音输入（见路线图）

## 许可证

[MIT](LICENSE)。DeepSeek、Apple、macOS 等名称是各自所有者的商标，这里只用来说明兼容性。
