# Mac 更新配置与发布前验证

## 构建

默认构建不需要 Sparkle。若要打包更新组件，可从 [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1) 下载 `Sparkle-for-Swift-Package-Manager.zip`，用 `TOUKEN_SPARKLE_ZIP` 指定绝对路径。打包脚本先比对该版本 [SwiftPM 公布的 SHA-256](https://github.com/sparkle-project/Sparkle/blob/2.11.1/Package.swift)。内置 Sparkle 需要同一开发者团队为应用和框架签名。临时签名构建不加载该框架。只配置 ZIP 或只配置签名信息会停止构建。

正式包还需要设置 `TOUKEN_UPDATE_CONFIG`，指向工程外的 plist 字典。以下四个字符串必填。

| 字段 | 填写内容 |
| --- | --- |
| Owner | 托管 Touken 仓库的 GitHub 用户名或组织名 |
| Track | 此安装包的渠道，填写 `stable` 或 `beta` |
| PublicKey | Sparkle 专属签名公钥，Base64 编码 |
| SigningIdentity | 本机可用的 Developer ID Application 完整签名身份 |

布尔值 `FeedPublished` 控制应用是否启用更新服务。默认值为 `false`，适用于离线构建，保留用户此前的偏好。计划通过 GitHub 分发的安装包在签名前设为 `true`，正式版使用 stable，候选版使用 beta。先发布已验收的应用 ZIP，核实公开下载内容，再发布指向该文件的签名清单。清单还不可用时，应用会提示稍后重试。旧版若未启用更新服务，需要手动升级一次。

首次发行前，先用已核验的 SDK 执行 `bin/generate_keys --account Touken -p` 核对已有公钥。仅在全新项目尚无密钥时，用 `bin/generate_keys --account Touken` 生成并安全备份私钥。只将公钥写入配置。后续版本沿用同一密钥。不要用测试密钥签署正式更新。私钥丢失后可能需要用户重新手动安装。

在独立源码包根目录配置好上述两个变量后，执行 `./build.sh .build rc`。主工程日用开发环境则使用 `./build.sh /绝对路径/新目录`。构建结束会启动已签名的可执行文件进行加载自检，不打开用户数据或连接更新源。签名版只用于已确认的发行目标。不要与日用版同时启动。两个渠道始终使用同一应用标识，分别设置正确的 Track 和递增构建号。预期的地址为 `https://raw.githubusercontent.com/<Owner>/Touken/updates/appcast.xml`。

在上传前验证 Developer ID 深度签名、时间戳、公证、票据和 Gatekeeper，再用最终应用生成只包含 Touken.app 的 ZIP。上架和公证提交不属于这些脚本的操作。验证升级时，核对旧记录、设置、已连接账户和重启后的版本，并在副本上验证回退。

## 生成 Touken 更新清单

`Release168/update_feed.py` 在本机生成并验证一个 [Sparkle 更新清单](https://sparkle-project.org/documentation/publishing/)。命令不会连接 GitHub，不会上传文件，也不会创建签名密钥。

1. 准备已完成 Mac 签名、公证和安装验收的 ZIP，以及每个版本的 UTF-8 纯文本更新说明。脚本核对包内配置和 Sparkle 签名，Apple 签名与公证需要在上一步独立验证。
2. 使用已核验的 Sparkle 2.11.1 工具。下面假定 `SPARKLE_SIGN_UPDATE` 指向 SDK 的 `bin/sign_update`，并已用专属钥匙串账户 `Touken` 配置签名。实际账户须与应用内的公钥对应。自动化可将 `--account Touken` 换成 `--key-stdin`，通过管道提供 Base64 编码的 32 字节种子。不要在命令参数、仓库或日志中保存私钥。
3. 每个渠道提供发布标签、原始 ZIP 和说明文件。下面的版本号仅为示例。输出目录需事先存在，清单不能覆盖已有文件。

首次发布可只提供 Stable 或只提供 Beta。清单工具只接受包内 `ToukenFeedPublished` 为布尔值 `true` 的应用。如果上一版已推送源码但尚未补齐发布附件或更新清单，先恢复上一版，再发布新版。

```sh
python3 -IB Release168/update_feed.py --sign-update "$SPARKLE_SIGN_UPDATE" --account Touken \
  --first --stable v168.0.44 Touken-168.0.44.zip stable.txt --out first/appcast.xml
```

后续发布传入上一份已发布的原始清单，并带上要保留的包。不要重新压缩已发布的版本。

```sh
python3 -IB Release168/update_feed.py --sign-update "$SPARKLE_SIGN_UPDATE" --account Touken \
  --previous first/appcast.xml --stable v168.0.44 Touken-168.0.44.zip stable.txt \
  --beta v168.0.45-beta Touken-168.0.45.zip beta.txt --out next/appcast.xml
```

- Stable 用户只接收未标记渠道的正式版。Beta 用户还接收标记为 `beta` 的版本。以 `CFBundleVersion` 比较新旧，新增构建号必须高于两个渠道已发布的最高编号。用户看到的版本号来自 `CFBundleShortVersionString`。
- 有正式版后每次都须提供 Stable。若新的 Stable 比已有 Beta 更新，可省略 Beta。只有首次发布使用 `--first`，后续用 `--previous` 启用版本回退和同号换包检查。
- 获得发布授权后，先确保 ZIP 可从对应 GitHub Release 标签下载，再将签名后的 `appcast.xml` 原样放在 Touken 仓库的 `updates` 分支根目录。下载地址由包内 `SUFeedURL` 的仓库所有者、发布标签和 ZIP 名称生成。请勿修改已签名文件的换行符或重新格式化 XML。
- 运行 `SPARKLE_SIGN_UPDATE="$SPARKLE_SIGN_UPDATE" python3 -IB Tests/test_update_feed.py -v` 可离线验证。测试使用临时测试包和内存密钥，不读取个人钥匙串。

### 正式签名后的安装测试

构建完成后，用从待验 ZIP 解压的 Touken.app 运行下面的检查。两个测试应用会复制该包的 Sparkle 组件，并使用配置中的 Developer ID 身份签名。升级在本机回环地址完成，测试应用使用独立标识、临时目录和一次性清单密钥。无需打开日用数据库、生成正式更新或发布到 GitHub。

```sh
TOUKEN_TEST_SIGNED_APP="/绝对路径/Touken.app" \
TOUKEN_UPDATE_CONFIG="$TOUKEN_UPDATE_CONFIG" \
SPARKLE_SIGN_UPDATE="$SPARKLE_SIGN_UPDATE" \
python3 -IB Tests/test_update_feed.py UpdateFeed.test_native_channel_selection -v
```

遇到安装错误 4005 时，先检查主程序与嵌套组件是否使用相同团队签名。若系统日志还显示 XPC 校验失败并返回 -67050，检查测试应用是否误用了临时签名。不要关闭运行时保护。
