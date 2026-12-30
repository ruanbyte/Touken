<p align="center">
  <img src="Assets/icon.svg" width="88" height="88" alt="">
</p>
<h1 align="center">Touken</h1>
<p align="center">
  <strong>在 Mac 菜单栏查看 AI 编程用量和剩余额度</strong><br>
  Apple 芯片 Mac · macOS 26 及以上 · 支持简体中文和英语
</p>
<p align="center">
  <a href="https://github.com/ruanbyte/Touken/releases"><strong>下载</strong></a> ·
  <a href="#快速上手">上手</a> ·
  <a href="#支持的工具">支持范围</a> ·
  <a href="Guide.zh-CN.md">指南</a> ·
  <a href="README.md">English</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Screenshots/overview-dark-zh.png">
  <img src="Screenshots/overview-zh.png" width="100%" alt="Touken 用量概览，展示分时用量、会话用量排行、项目和模型占比">
</picture>
<p align="center"><sub>截图来自 Mac 应用，项目、会话和额度均为示例数据。</sub></p>

## 快速上手

1. 在 [Releases](https://github.com/ruanbyte/Touken/releases) 下载并打开 DMG，也可以解压文件名以 `-macOS-arm64.zip` 结尾的安装包。将 **Touken** 拖到「应用程序」，再从那里打开。
2. 选好要统计的工具，点「**仅统计本机用量**」，无需登录。在其中一个工具里完成一次任务，再点菜单栏里的 Touken 查看用量。
3. 想看额度和重置时间，可以到「**设置 → 工具与账户**」连接支持的服务。只看本机用量可以跳过这一步。

Touken 默认每天检查更新。有新版本时，点击明暗切换左侧的下载箭头即可查看并安装。也可选择「Touken → 检查更新」。在「设置 → 软件更新」中可关闭自动检查，或开启自动安装。

## 悬浮额度栏

<a href="Screenshots/floating-zh.png"><img align="right" width="36%" src="Screenshots/floating-zh.png" alt="悬浮额度栏显示 Codex 和 Grok Build 的剩余额度，悬停时展开 Codex 两个周期的重置时间"></a>

全屏写代码时，也能随时看到还剩多少额度。每个工具显示各周期中剩余比例最低的一项，鼠标移到图标上就能看各自的重置时间。

点菜单栏面板顶部的双窗口图标，或在 Touken 位于前台时按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>E</kbd>。拖动把手就能停靠在屏幕任意一边。关掉主窗口也能继续看，读数过期时悬浮栏会自动收起。

<br clear="right">

## 模型检测

想知道回答更像哪个模型？在「模型检测」下载指纹库，选定同一个模型，分三次新建对话发送题目。每次复制完整回答，智能剪贴板识别后会自动复制下一题。也可以关掉智能剪贴板，逐题粘贴。

Touken 在 Mac 上比对三份回答。**排名反映回答与指纹库样本的相似程度，无法证明服务实际调用了哪个模型。**

<a href="Screenshots/detection-zh.png"><img width="100%" src="Screenshots/detection-zh.png" alt="模型检测示例，收到三份回答后显示候选模型排名"></a>

## 找到用量高峰对应的会话

页首概览图中，下午 2 点到 3 点的用量最高。打开「会话分析」，展开「核对导入结果」，就能看到这一个会话在该时段用了约 17.2 万 tokens。点这一行，还能查看每条用量记录。

<p align="center">
  <a href="Screenshots/menu-zh.png"><img src="Screenshots/menu-zh.png" width="26%" alt="菜单栏面板，显示常用工具、剩余额度和最近会话"></a>
  <a href="Screenshots/sessions-zh.png"><img src="Screenshots/sessions-zh.png" width="71%" alt="展开的 Codex 会话，显示输入、输出、未计入的缓存读取和四小时用量"></a>
</p>

- **把子代理放回主会话。** 日志能确认归属时，Codex 子代理的用量会计入主会话。展开即可单独查看每个子代理的用量。无法确认归属的会话保持独立。
- **按项目和模型比较。** 图表可在 token 用量和 API 估价之间切换。排除缓存读取会改变用量统计，估价仍按原始明细和适用单价计算。实际扣款以服务商账单为准。

## 支持的工具

本机统计依赖工具留下的用量记录。能否查询额度取决于工具版本、账户和套餐。Touken 只显示有来源的读数，不用本机用量推算套餐余额。

| 工具 | 本机用量来源 | 额度或余额 |
| --- | --- | --- |
| Codex | 会话和归档记录 | 连接 Codex CLI 查询 |
| Claude Code | 会话日志 | 可选接入状态栏脚本 |
| Grok Build | 编辑器记录与项目索引 | 通过已登录的 Grok CLI 查询，支持 2.x |
| GitHub Copilot CLI | 会话数据库，不含编辑器补全 | 实验性，取决于 CLI 返回的额度字段 |
| Antigravity | 兼容的会话数据或状态栏日志 | 实验性，需 `agy` 与账户均支持 |
| OpenCode | 数据库和消息文件 | 需单独连接 OpenCode Go |
| Kilo Code | 数据库和兼容的编辑器任务 | 只读查询积分余额 |
| Cline | 编辑器任务和兼容的 CLI 会话 | 在服务商处查看 |
| Gemini CLI | 兼容的历史会话 | 在仍可用的 CLI 中查看 |

Grok Build 按编辑器选定的模型估价，实际调用的模型可能不同。额度读数过期后，对应工具会暂时从悬浮栏收起，刷新成功后自动显示。更多细节见[各工具支持范围](Guide.zh-CN.md#支持范围)。

## 数据与隐私

统计本机用量无需注册 Touken 账户。首次连接前可以取消勾选「在本机分析会话」。开启分析后，默认显示能从日志中确认的会话标题。标题只在内存中使用，不写入用量历史、备份或导出文件。隐藏项目名时也会隐藏标题。

联网查询额度、设备配对和团队同步分别授权。共享屏幕前请留意，悬浮栏会显示在其他窗口上方。详见[数据与隐私](PRIVACY.md)和[私密反馈说明](SECURITY.md)。请勿把账号、原始日志或备份发到公开问题区。

<details>
<summary><strong>从源码构建和测试</strong></summary>

需要 Apple 芯片 Mac、macOS 26 及以上版本、Xcode 26 或兼容工具链、Python 3 和 zstd。默认从 `/opt/homebrew/opt/zstd` 读取 zstd，其他位置可设置 `ZSTD_PREFIX`。

在源码包根目录核对原始文件，再构建验证版。

```sh
shasum -a 256 -c SOURCE.sha256
./build.sh .build
open ".build/Touken Validation.app"
```

验证版的偏好和用量历史独立保存。同一 Mac 用户下，设备配对、团队回执和 Claude Code 配置共用。

运行回归测试需要已登录的 macOS 图形会话、Git 和官方签名的 Node.js 24.2 及以上版本。执行 `./build.sh .build-tests test`，测试使用模拟数据与本机回环服务。详见[构建和更新说明](RELEASE.md)。

</details>

## 特别感谢 CodeBurn

感谢 **AgentSeal** 和每一位为 [CodeBurn](https://github.com/getagentseal/codeburn) 做出贡献的开发者。Touken 在读取本地会话记录、统计缓存用量和估算不同模型的费用时，都借鉴了你们的工作。

每款编程工具记录用量的方式都不太一样。谢谢你们把处理这些差异的经验写进代码，开放给整个社区。大家可以据此核对数字、发现误差，也能在这个基础上做出自己的工具。

## 许可

Touken 自有代码和文档采用 [MIT 许可](LICENSE)。另见[品牌说明](BRAND.md)、[第三方声明](NOTICE.md)和[图标来源](marks/NOTICE.md)。
