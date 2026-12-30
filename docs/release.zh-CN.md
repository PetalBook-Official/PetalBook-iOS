# 发布新版本

[English](release.md)

打标签会生成一个草稿；发布这个草稿，才会把应用交给 Apple。没有别的途径会这样做。

| 标签 | GitHub 上的标记 | 去向 |
|---|---|---|
| `v1.2.3-rc.1` | Pre-release | TestFlight 的内部测试员 |
| `v1.2.3` | 正式发布 | Apple 审核，通过后自动上架 |

这里说的是连接官方服务器的应用。连接测试服务器的版本见 [test-build.zh-CN.md](test-build.zh-CN.md)。

## 步骤

1. 把这一版的内容合并到 `main`，等那里的 CI 变绿。
2. 给这个提交打标签并推送：`git tag v1.2.3-rc.1 && git push origin v1.2.3-rc.1`。
3. 等工作流 “Release” 跑完。它不用任何密钥就打包好应用，并生成带安装包归档的草稿。
4. 打开草稿。如果是 App Store 里的更新，把每个 `WRITE HERE` 换成更新内容，应用页面有几种语言就写几个标题
   （`## en-US`、`## zh-Hans`）。应用的第一个版本不需要写。
5. 按 **Publish**。同一个归档会被签名、检查、上传，然后按上表送出。

某一步失败时，日志会说明原因。处理好之后选 **Re-run failed jobs**：每一步都会先看 Apple 那边已有什么，所以不会重复上传，
也不会重复送审。只改了发布说明的文字，重跑也会读到新的。一次运行在 30 天内可以重跑，超过之后请打新标签。
请一个接一个地发布：几个同时排队时，GitHub 只保留最后一个，其他的要重跑。

## 版本号

- 版本号就是去掉 `-rc.N` 的标签，不需要改工程文件。
- 构建号是这次运行开始的分钟（UTC）加运行序号，例如 `202612310405.7`。它会自己变大，也大于 `scripts/test-build.sh`
  生成的构建号；重跑时保持不变。
- `1.2.3` 上架以后，Apple 不再接受这个版本的任何构建，候选版也不行：请改用 `1.2.4`。

## 什么会拦下发布

`scripts/release-check.sh` 在构建前、构建后和签名后各检查一次。出现下列情况时发布会停止：

- 标签不在 `main` 上，或者标签和 GitHub 上的标记不一致；
- 这是开发版或测试版、用了某台机器自己的设置，或者连接的不是 `https://web.petalbook.app`。脚本里特意也写了这个地址：
  要换服务器，两处都要改；
- 界面不是来自 `engine/go.mod` 指定的 Core，或者缺少官方服务器的默认内容；
- 归档不是由这个工作流从这个标签做出来的（用 GitHub 的来源证明核对）；
- 签名里没有“通过 Apple 登录”，或者没有服务器地址；
- 另一个版本已经在 Apple 那里，或者被拒的版本还没有处理完；
- 缺少某个密钥。日志会写出它的名字。

**现在指定的 Core（`4dae2b3a`）比 `cda91c67` 旧**，而从 `cda91c67` 开始才有官方默认内容（`VITE_PETALBOOK_OFFICIAL=1`）。
现在发布也能用，但首次打开时，登录页要等服务器回答后才会显示各种登录方式；日志里会有提醒。换用新的 Core 见
[engine.zh-CN.md](engine.zh-CN.md)。

## 一次性的准备

只有所有者能做，任何内容都不放进仓库。

1. **GitHub**，Settings → Environments：新建 `release`。在 “Deployment branches and tags” 里选 “Selected branches and tags”，
   添加**标签**规则 `v*`。要在第一次发布之前做好：缺少这个环境时 GitHub 会自动建一个，而那个不设任何限制。
   再加一条标签规则（Settings → Rules），只允许所有者创建 `v*`，会更稳妥。
2. **App Store Connect**，Users and Access → Integrations → App Store Connect API：新建一个团队密钥，角色选 **App Manager**。
3. **开发者账号**：标识符 `app.petalbook.ios` 打开 Sign in with Apple 和 Associated Domains；新建一个 Apple Distribution
   证书，从“钥匙串访问”导出为带密码的 `.p12`；再用这两样新建一个 App Store Connect 类型的描述文件。
4. **App Store Connect** 的应用页面：在 TestFlight 里建一个内部测试群组；第一次正式发布前，还要填好应用页面
   （介绍、截图、隐私、年龄分级、价格、审核联系人）。
5. 把下面这些密钥放进**环境** `release`，不要放进仓库自己的 secrets：

| 名称 | 内容 |
|---|---|
| `ASC_KEY` | 密钥 `.p8` 文件里的文字 |
| `ASC_KEY_ID`、`ASC_ISSUER_ID` | 在 App Store Connect 里，密钥旁边 |
| `DISTRIBUTION_CERTIFICATE` | `.p12` 的 base64：`base64 -i file.p12 \| pbcopy` |
| `DISTRIBUTION_CERTIFICATE_PASSWORD` | 它的密码 |
| `PROVISIONING_PROFILE` | 描述文件的 base64 |

证书和描述文件大约一年到期。到时重新做这两样，并替换后三个密钥。已经上架的应用不受影响。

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
sh scripts/release.test.sh       # 版本号、构建号、各项检查、描述文件
node --test tools/release/*.test.mjs       # App Store Connect，用替身代替 Apple 的服务器
```

CI 会运行这两项。先运行 `scripts/engine.sh` 和 `scripts/web.sh`，就能在任何一台 Mac 上打包：`scripts/release-archive.sh 1.2.3 1`。

## 没有测试过

所有需要密钥或标签的部分：工作流 “Release” 本身、签名、上传、Apple 服务器的回答、TestFlight 和审核。导出后仍保留
“通过 Apple 登录”和服务器地址，这一点只有其他项目的经验；如果缺少，签名后的检查会在上传之前停止发布。
