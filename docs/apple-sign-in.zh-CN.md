# App 内的“通过 Apple 登录”

[English](apple-sign-in.md)

**编写时没有 Mac：尚未编译，也没有运行过。** 需要检查的内容见[文末](#需要在-mac-和真机上检查)。

按钮由网页绘制，使用 Apple 的配色，与其他登录方式并列。点按后，App 打开 Apple 的原生窗口，而不是 Apple 的网页。
约定见 Core 的 `docs/api.md`（`POST /api/app/signin/apple`）和 `docs/design/apps.md` §7.2。

## 登录窗口

1. 网页调用 `signin.external` 或 `account.reauthenticate`，并带上 `native: "apple"`，这个值取自登录方式本身。没有它或是其他值时，
   照旧打开网页登录窗口。组织的单点登录始终使用网页登录窗口。
2. App 先向服务器开始一次登录，再打开窗口，其中的 `nonce` 由这次登录的密钥算出。服务器算出同样的值，因此一个回答只能用于一次登录。
3. 身份令牌、授权码，以及首次登录时的姓名，由 App 直接交给服务器。网页只得到结果。

| 窗口的结果 | 之后 |
|---|---|
| 有回答 | 以服务器的答复为准。被拒绝时如实告知，不再用网页登录窗口重试 |
| 用户关闭 | `canceled` |
| 超过 10 分钟 | `failed`、`expired` |
| 其他错误 | 在同一次登录中改用网页登录窗口。设备没有登录 Apple 账户，或构建没有这项授权时，就是这样 |

## Apple 告知授权已结束

用户可以在 Apple 账户的设置中停止对 PetalBook 使用 Apple 登录。按照
[TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)
的要求，App 应回到未登录的状态，并删除设备上的数据。

- **通过 Apple 原生窗口登录的**，App 把 Apple 给这位用户的标识与登录信息一起存在钥匙串里，登录结束时删除。通过网页登录窗口登录的没有这个标识，
  只有服务器会得到通知。
- **查询状态的时机**：收到系统通知（`credentialRevokedNotification`）时，以及每次回到前台时，因为 App 没有运行就收不到通知。
  只有 `revoked` 算数，“找不到”和出错都不算。有登录正在进行时，先不处理。
- **然后询问我们的服务器**，这个账号是否仍可用 Apple 登录：

| 服务器 | App |
|---|---|
| 已结束这台设备的登录 | 退出登录并清除 |
| Apple 仍然关联 | 同上 |
| Apple 已不再关联，设备的登录仍有效 | 保持登录。这是用户在 PetalBook 里移除了 Apple，由服务器告知了 Apple |
| 没有回答 | 不做处理，下次再问 |

- **这里的退出登录**与平常相同：清除令牌、cookie、存储的页面和文件。还没有发给任何服务器的文字会保留，因为别处没有。

这是 [shell.zh-CN.md](shell.zh-CN.md) 中“只有服务器能结束登录”的例外，确定后应同步修改该处。

## 签名

- `Config/PetalBook.entitlements` 包含 `com.apple.developer.applesignin`，只用于 App，不用于测试。使用自动签名时，如果标识符尚未开启这项功能，
  Xcode 会将其开启。
- 未加入 Apple Developer Program 的团队不能为它签名：在 `Config/Local.xcconfig` 中写 `APP_ENTITLEMENTS =` 即可去掉，届时使用网页登录窗口。
- **还缺 `com.apple.developer.associated-domains`。** 网页登录窗口返回到 `https` 地址，Apple 为此要求
  `webcredentials:<服务器的主机名>`（[需求第 7 项](core-requests.zh-CN.md)）。目前的构建都没有，因此在真机上，网页登录窗口很可能打不开，
  Google 等其他方式也一样。各种构建的主机名不同，需要单独修改。

## 上架相关

- **4.8**：Apple 与其他登录方式并列，并且可以隐藏邮箱地址。
- **隐私清单和 App Store Connect 中的问卷**：App 现在会把 Apple 窗口给出的姓名和邮箱交给服务器，而 `NSPrivacyCollectedDataTypes` 仍是空的。
  这是就整个 App 对 Apple 的声明，应与隐私政策一起确定。

## 需要在 Mac 和真机上检查

- 能否编译，以及 `SignInTests.swift` 中 “Apple's own sheet” 部分的测试。
- 在已登录 Apple 账户的设备上：登录、仅首次提供姓名、隐藏邮箱、取消、关联、再次验证身份，以及打开的账号与通过网页登录时相同。
- 在没有登录 Apple 账户的设备上：系统显示什么，之后是否打开网页登录窗口。
- 不带这项授权签名的构建。
- 在“设置”中停止使用 Apple 登录，分别在 App 打开、在后台和已结束时；以及在 PetalBook 中移除 Apple 后仍保持登录。
- 模拟器在登录后报告什么状态。如果是 `revoked`，App 会在模拟器上退出登录。
- iPhone SE（包括大字体）：不滚动就能看到 Apple 按钮。
