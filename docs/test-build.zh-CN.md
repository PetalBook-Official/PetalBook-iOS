# 给测试者的构建

[English](test-build.md)

用于 TestFlight 之外的测试：与正式版（Release）相同，只是连接测试服务器，并显示“测试”字样。它不是提交到 App Store 的版本。
TestFlight 用的版本在地址前加 `--testflight` 制作，见 [release.zh-CN.md](release.zh-CN.md)。

| | 正式版（Release） | 测试版（Test） |
|---|---|---|
| 服务器 | 官方服务器，取自 `build/server.json`；传入其他地址会停止构建 | 构建时传入；没有传入会停止构建 |
| 主屏幕上的名称 | PetalBook | PetalBook Test |
| `shell.info` 里的 `channel` | `release` | `test` |
| 界面更新 | 关闭 | 关闭 |
| 标识符（Bundle ID） | `app.petalbook.ios`，通知扩展是 `app.petalbook.ios.push` | 相同 |
| 推送通知用的 Apple 服务 | 正式环境 | 开发环境（TestFlight 版用正式环境） |

两者运行时都不能改连其他服务器。`scripts/server-origin.test.sh` 检查各配置接受哪个地址。

服务器的主机名也写在 App 的签名里，网页登录窗口才能返回。`scripts/test-build.sh` 以 `SERVER_HOST` 传入，不一致时会停止构建。

## 制作

```bash
scripts/web.sh ../PetalBook-Core
scripts/test-build.sh https://test.example.com:8443
```

- 测试版按上面的命令制作，不设 `VITE_PETALBOOK_OFFICIAL`。TestFlight 版和正式版要为网页设上它：
  `VITE_PETALBOOK_OFFICIAL=1 scripts/web.sh ../PetalBook-Core`，界面里才带有正式服务器的默认值（Core 的
  `docs/design/apps.md`，“Before the first answer”；早于 `cda91c67` 的 Core 忽略它）。`vendor-web/` 保留上一次构建的结果，换另一种版本前要重新运行 `scripts/web.sh`。
- 地址用 `https`，带端口，不带路径。它不写进本仓库，但拿到 App 的人可以从中读出来。
- 地址后面可以加版本号和构建号，例如 `… 0.1.0 7`。不写时，版本号用项目里的，构建号用当前的 UTC 时间（精确到分钟），
  所以总比上一次大。
- 归档放在 `build/`，git 会忽略它。
- `Config/Local.xcconfig` 里没有 `DEVELOPMENT_TEAM` 时，脚本停在签名这一步，留下未签名的归档，退出码为 3。它从不上传。

## 上传需要的内容

2026-12-24 查阅了 Apple 的说明。

| 项目 | 状态 |
|---|---|
| 图标 | 已有，归档里也有 |
| 隐私清单 | 已有，并声明了收集的数据，由负责人确认（[apple-sign-in.zh-CN.md](apple-sign-in.zh-CN.md#上架相关)）。写明了使用 `UserDefaults`（理由 `CA92.1`，App 自己的设置）：缺少这一项，App Store Connect [不接受](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) |
| 加密 | 构建里不写（没有 `ITSAppUsesNonExemptEncryption`），所以每次上传后 App Store Connect 都会问，**由所有者回答**（[怎么答](release.zh-CN.md#apple-关于加密的问题)），因为这是对 Apple 的声明（[规则](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)） |
| 相机 | 已有 |
| 麦克风 | 已补上：文件选择里的“录像”需要它 |
| 通知 | 设备自己发出的提醒，以及服务器推送的通知。iOS 的询问不需要说明文字。App 带有推送权限，还有一个使用单独标识符的扩展 |
| 位置、通讯录 | 没有使用 |
| 照片图库 | 选择图片不需要说明。iOS 是否会提供“把页面里的图片存到照片”还不确定；如果会，就需要一条说明 |
| 隐私政策、收集哪些数据、审核 | 没有查：外部测试和 App Store 才涉及 |

## 负责人要做的

1. 在开发者账户里建立标识符 `app.petalbook.ios`（打开 Push Notifications）和扩展用的 `app.petalbook.ios.push`
   （见 [release.zh-CN.md](release.zh-CN.md#一次性的准备)），并在 App Store Connect 里建立 App。
   已决定测试版也用这个标识符，不另设（2026-12-25），所以只有一个 App，以后从 App Store 安装的正式版会取代测试版。
   每个服务器在设备上有各自的存储：换成正式版后要重新登录，也看不到测试服务器的内容；
   测试服务器的登录和草稿仍留在设备上，再装回测试版就能看到。删除 App 会一起删掉它们。
   对 Apple 登录来说，两者也是同一个 App，会影响两个服务器：见 [apple-sign-in.zh-CN.md](apple-sign-in.zh-CN.md#上架相关)。
2. 在负责签名的 Mac 上登录 Xcode，并把团队写进 `Config/Local.xcconfig`。
3. 用测试服务器的地址运行 `scripts/test-build.sh --testflight`，在 Xcode 的 Organizer 里打开归档，上传用于内部测试
   （[详细步骤](release.zh-CN.md#第一次上传手动)）。
4. 在 TestFlight 里建立内部测试组并加入测试者，他们必须是 App Store Connect 的用户。每个构建可用 90 天。

## Core 还要补的

设置里没有“关于”，网页也不调用 `shell.info`，所以 App 里面看不出是测试版，只有主屏幕上的名称能看出来。
希望 Core 在设置里加上“关于”，显示版本；`channel` 为 `test` 时注明“测试版”。
`shell.info` 提供 `app`（`0.1.0`）、`channel`（`development`、`test` 或 `release`），以及新增的 `build`（`202612240130`）；
Core 的 `docs/design/apps.md` §7.2 的约定里还没有 `build`。

## 未测试

签名和上传；在真机上运行；用相机录制有声音的视频；把页面里的图片存到照片；Apple 是否接受这个归档。

WebKit 的防跟踪功能会不会在几周后清掉登录：cookie 存在网页的存储里，而服务器自己的地址从没作为页面打开过。
目前没有迹象。测试期间请留意有没有人没有退出却被登出。
