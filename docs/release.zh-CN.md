# 发布新版本

[English](release.md)

打标签会生成一个草稿；发布这个草稿，就会把应用交给 Apple。第一次上传则在 Xcode 里手动完成，见[下文](#第一次上传手动)。

| 标签 | GitHub 上的标记 | 服务器 | 去向 |
|---|---|---|---|
| `v1.2.3-rc.1` | Pre-release | 测试服务器，地址由环境 `release` 给出。使用配置 `TestFlight` | TestFlight 的内部测试员 |
| `v1.2.3` | 正式发布 | 只能是官方服务器 | Apple 审核，通过后自动上架 |

**测试服务器的地址不会出现在本仓库**、日志或发布页里。拿到应用的人能从中读出地址，而发布页上的文件是公开的。所以预发布版只附上界面和引擎。
应用等草稿发布时才制作，并在同一个任务里检查、签名、上传，不留下任何文件。

**TestFlight 版**与商店版只有两点不同：连接的服务器，以及会在设备上保存空间（`ENGINE_WRITES`，界面也由同一个设置得知）。它不会在任何地方
显示“测试”字样。配置 `Test` 会在主屏幕和“设置 → 关于”里显示，用于 TestFlight 之外的测试；同一台设备上，两者会互相取代，见 [test-build.zh-CN.md](test-build.zh-CN.md)。

## 步骤

1. 把这一版的内容合并到 `main`，等那里的 CI 变绿。
2. 给这个提交打标签并推送：`git tag v1.2.3-rc.1 && git push origin v1.2.3-rc.1`。
3. 等工作流 “Release” 跑完。它不用任何密钥。正式版会打包好应用，并把归档附在草稿上。
   预发布版只附上各部分，并用虚构的地址试打包一次。
4. 打开草稿。如果是 App Store 里的更新，把每个 `WRITE HERE` 换成更新内容，应用页面有几种语言就写几个标题
   （`## en-US`、`## zh-Hans`）。应用的第一个版本不需要写。
5. 按 **Publish**。正式版用的就是那个归档；预发布版这时才为测试服务器打包。之后签名、检查、上传，并按上表送出。
   预发布版会标为仅供内部测试，所以永远不能上架。

某一步失败时，日志会说明原因。处理好之后选 **Re-run failed jobs**：每一步都会先看 Apple 那边已有什么，所以不会重复上传，
也不会重复送审。只改了发布说明的文字，重跑也会读到新的。一次运行在 30 天内可以重跑，超过之后请打新标签。
请一个接一个地发布：几个同时排队时，GitHub 只保留最后一个，其他的要重跑。

## 第一次上传（手动）

它不需要 CI，测试也不必等 CI。所有者要在 Mac 前。事先要有：[应用记录和测试群组](#一次性的准备)、Xcode 里登录的所有者账号
（Settings → Accounts），以及 `Config/Local.xcconfig` 里的团队。

```bash
(cd ../PetalBook-Core/web && npm ci)
scripts/web.sh ../PetalBook-Core      # Core 停在 scripts/core-pin.sh 给出的提交；不要设 VITE_PETALBOOK_OFFICIAL
scripts/engine.sh
scripts/test-build.sh --testflight https://test.example.com:8443 0.1.0
TEST_SERVER=https://test.example.com:8443 python3 scripts/check-archive.py testflight build/PetalBook-TestFlight-0.1.0-….xcarchive
open build/PetalBook-TestFlight-0.1.0-….xcarchive
```

在 Xcode 的 Organizer 里按 **Distribute App**，再选 **TestFlight Internal Only**。这样的构建永远不能上架，正适合连接测试服务器的版本。
签名交给 Xcode 管理：证书由 Apple 保管，不用导出任何东西。几分钟后构建会出现在 TestFlight；如果群组没有设成自动接收所有构建，就在那里把它加进去。

以后可以照样手动上传，也可以打标签。标签的构建号在推送时就定下了：先发布它的草稿，再手动做下一个构建，否则它的构建号会更小。

## 版本号

- 版本号就是去掉 `-rc.N` 的标签，不需要改工程文件。
- 构建号是这次运行开始的分钟（UTC）加运行序号，例如 `202612310405.7`。它会自己变大，也大于 `scripts/test-build.sh`
  生成的构建号；重跑时保持不变。
- `1.2.3` 上架以后，Apple 不再接受这个版本的任何构建，候选版也不行：请改用 `1.2.4`。

## 什么会拦下发布

`scripts/release-check.sh` 检查用什么来制作，`scripts/check-archive.py` 在签名前后检查应用本身。出现下列情况时发布会停止：

- 标签不在 `main` 上，或者标签和 GitHub 上的标记不一致；
- 这是开发版或测试版、用了某台机器自己的设置，或者连接的不是 `https://web.petalbook.app`。脚本里特意也写了这个地址：
  要换服务器，`build/server.json`、`Config/Base.xcconfig` 和 `scripts/check-archive.py` 都要改；
- 预发布版没有测试服务器的地址（密钥 `TEST_SERVER`），或者连接的不只是它；
- 商店版会在设备上保存空间，或 TestFlight 版不会；或者应用申请了 App Group 或推送，而这一版不应该有。两者都写在
  `scripts/check-archive.py` 开头，各占一行，要改就是有意为之；
- 版本、图标、权限说明、隐私清单、后台模式或应用向系统申请的权限与仓库里写的不同；
- 界面不是来自 `engine/go.mod` 指定的 Core，或者缺少官方服务器的默认内容；
- 附件不是由这个工作流从这个标签做出来的（用 GitHub 的来源证明核对）；
- 签名里没有“通过 Apple 登录”，或者没有服务器地址；
- 另一个版本已经在 Apple 那里，或者被拒的版本还没有处理完；
- 缺少某个密钥。日志会写出它的名字。

**现在指定的 Core（`4dae2b3a`）比 `cda91c67` 旧**，而从 `cda91c67` 开始才有官方默认内容（`VITE_PETALBOOK_OFFICIAL=1`）。
现在发布也能用，但首次打开时，登录页要等服务器回答后才会显示各种登录方式；日志里会有提醒。换用新的 Core 见
[engine.zh-CN.md](engine.zh-CN.md)。

## 一次性的准备

只有所有者能做，任何内容都不放进仓库。第一次手动上传只需要应用的标识符、应用记录和测试群组（第 3、4 条里），其余都只给 CI 用。

1. **GitHub**，Settings → Environments：新建 `release`。在 “Deployment branches and tags” 里选 “Selected branches and tags”，
   添加**标签**规则 `v*`。要在第一次发布之前做好：缺少这个环境时 GitHub 会自动建一个，而那个不设任何限制。
   再加一条标签规则（Settings → Rules），只允许所有者创建 `v*`，会更稳妥。
2. **App Store Connect**，Users and Access → Integrations → App Store Connect API：新建一个团队密钥，角色选 **App Manager**。
3. **开发者账号**：标识符 `app.petalbook.ios` 打开 Sign in with Apple 和 Associated Domains；新建一个 Apple Distribution
   证书，从“钥匙串访问”导出为带密码的 `.p12`；再用这两样新建一个 App Store Connect 类型的描述文件。
4. **App Store Connect** 的应用页面：用标识符 `app.petalbook.ios` 建好应用记录；在 TestFlight 里建一个内部测试群组；第一次正式发布前，还要填好应用页面
   （介绍、截图、隐私、年龄分级、价格、审核联系人）。
5. 把下面这些密钥放进**环境** `release`，不要放进仓库自己的 secrets：

| 名称 | 内容 |
|---|---|
| `ASC_KEY` | 密钥 `.p8` 文件里的文字 |
| `ASC_KEY_ID`、`ASC_ISSUER_ID` | 在 App Store Connect 里，密钥旁边 |
| `DISTRIBUTION_CERTIFICATE` | `.p12` 的 base64：`base64 -i file.p12 \| pbcopy` |
| `DISTRIBUTION_CERTIFICATE_PASSWORD` | 它的密码 |
| `PROVISIONING_PROFILE` | 描述文件的 base64 |
| `TEST_SERVER` | 测试服务器的地址，给预发布版用：`https`、小写、带端口、不带路径。要放在 secret 里，不要放在 variable 里，后者会显示出来 |

证书和描述文件大约一年到期。到时重新做这两样，并替换与它们有关的三个密钥。已经上架的应用不受影响。

## 为什么用证书，而不用 Apple 的云端签名

2026-12-31 查阅了 Apple 的文档。

| | 证书和描述文件（采用） | 云端签名 |
|---|---|---|
| 密钥角色 | App Manager | Admin |
| 所有者要做的 | 密钥、证书、描述文件 | 只要密钥 |
| 每年 | 重做证书和描述文件 | 无 |
| 密钥泄露时 | 别人能上传和送审版本，并在证书撤销前以我们的名义签名 | 同左，还能管理人员、证书和整个账号 |

`xcodebuild -exportArchive` 可以用 App Store Connect 密钥，以 Apple 代管的证书签名（`-allowProvisioningUpdates`、
`-authenticationKeyPath`）。但按 [Apple 的角色表](https://developer.apple.com/help/account/access/roles/)，只有 Account Holder
和 Admin 能用那种证书；其他角色需要额外的权限，而文档只说可以给人。[密钥](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/)
只有角色，Apple 没有说过能给它这个权限，其他项目的说法也不一致。为了省下一年一次的文件而保管 Admin 密钥，不值得。

个人密钥也不行：按 Apple 的文档，它不能访问证书和描述文件。

**不用 fastlane：** `xcodebuild`、`altool` 和 Apple 的接口已经够用；调用接口的是一个没有依赖的小脚本
（`tools/release/store.mjs`）。接触密钥的外来程序越少越好。

## 检查

```bash
sh scripts/release.test.sh       # 版本号、构建号、各项检查、描述文件、隐藏的地址
node --test tools/release/*.test.mjs       # App Store Connect，用替身代替 Apple 的服务器
```

CI 会运行这两项。先运行 `scripts/engine.sh` 和 `scripts/web.sh`，就能在任何一台 Mac 上打包：
`scripts/release-archive.sh release 1.2.3 1`，或 `TEST_SERVER=… scripts/release-archive.sh testflight 1.2.3 1`。

`scripts/check-archive.py` 可以检查任何归档或应用，会列出所有问题，但不会显示地址：

```bash
python3 scripts/check-archive.py release build/PetalBook.xcarchive
TEST_SERVER=… python3 scripts/check-archive.py testflight PetalBook.app
```

## 没有测试过

手动上传，以及所有需要密钥或标签的部分：工作流 “Release” 本身、签名、上传、Apple 服务器的回答、TestFlight 和审核。导出后仍保留
“通过 Apple 登录”和服务器地址，这一点只有其他项目的经验；如果缺少，签名后的检查会在上传之前停止发布。
