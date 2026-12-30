# 代码来源与授权范围

- Touken 由 [ruanbyte](https://github.com/ruanbyte) 开发。自有代码和文档采用 [MIT 许可](LICENSE)。
- Touken 名称和巨嘴鸟图标保留品牌权利，允许随原版分发。详见[品牌使用说明](BRAND.md)。
- 感谢 [CodeBurn](https://github.com/getagentseal/codeburn)。来自 CodeBurn 0.9.29 的部分保留 AgentSeal 的 MIT 许可及其上游声明，详见 [CodeBurn-Notices.txt](Core/Sample/CodeBurn-Notices.txt)。
- Mac 应用的 `Contents/Resources` 目录包含 `LICENSE.txt`、`BRAND.md` 及 `CodeBurn-Notices.txt`。
- 构建从本机 Zstandard 安装目录读取 zstd 静态库及头文件，应用中保留该安装目录的 LICENSE，文件名为 zstd-LICENSE.txt。源码包不内附 zstd 库。
- 工具名称和图标仅用于识别兼容对象，商标归原权利人所有。应用和源码均包含九种工具的图标及相应声明，见[图标来源与声明](marks/NOTICE.md)。第三方许可与署名不代表获得商标授权或官方背书。
- 启用软件更新组件的 Mac 构建使用 [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1)，完整许可随应用放在 `Contents/Resources/Sparkle-LICENSE.txt`。源码包不内附 Sparkle 二进制文件。

## 本机会话标题

Codex 标题索引的时间戳和改名处理参照 CodeBurn 0.9.29 的 `src/codex-session-index.ts`，Claude Code 的标题字段参照 `src/parser.ts`。Touken 仅读取明确的标题字段，不从聊天正文生成标题。

## 内置 API 参考价
速度档位、长上下文和缓存写入时长规则适配自 CodeBurn 0.9.29 的 `src/models.ts`、`src/providers/codex.ts` 和 `src/parser.ts`。构建时复用该版本快照中的速度倍率和 Flex 单价。

在线计价逻辑适配自 CodeBurn 的 src/models.ts，汇率逻辑适配自 mac/Sources/CodeBurnMenubar/CurrencyState.swift。在线更新来源为 LiteLLM，换汇使用 Frankfurter v2。内置价格取自 CodeBurn 0.9.29 的本地价格快照，基于 LiteLLM 数据整理。随附 AgentSeal 的 CodeBurn-Notices.txt 和 Berri AI 的 PricingAssets/LiteLLM-LICENSE.txt。快照日期是数据版本日期，不代表各模型价格的生效日期。

## 模型检测

模型检测采用 [Dubias](https://github.com/Ikaleio/dubias/tree/faad7e4c3a79715b81864e075ca0a0aa17c3681a) 的多语言模板、测试样例及 lmfpd-sdk 0.4.0 的本地评分部分（含 WebAssembly）。应用资源 DetectionAssets 内保留 [Dubias MIT 许可](DetectionAssets/Dubias-LICENSE.txt)。可选指纹数据包 lmfpd-data 单独下载，导入时核对许可。
