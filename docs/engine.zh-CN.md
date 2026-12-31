# App 里的引擎

[English](engine.md)

Core 的手机引擎（`client/phone`）把选定的空间保留在设备上，没有网络也能阅读和编辑。App 以库的形式带着它。

**只在 Debug 和 Test 构建里打开：**由 `Config/*.xcconfig` 里的 `ENGINE_WRITES` 决定。Release 构建里带着它，但从不打开，
也不会告诉界面有它。在 App 里无法更改。

| 位置 | 内容 |
|---|---|
| `engine/bind` | 很薄的 Go 层：引擎、调用和应答都是编号，其余都是字符串和字节 |
| `engine/lib` | 同样的内容，写成 C 函数 |
| `scripts/engine.sh` | 把库构建到 `vendor-engine/`，不提交进仓库 |
| `PetalBook/Engine.swift` | Swift 这一侧：`Engine`、`Engine.Body` |
| `PetalBook/EngineLife.swift` | 数据目录，以及进后台时的暂停 |
| `PetalBook/EngineKeeper.swift` | 当前打开的是谁的引擎，以及页面要求的事：`copies.set`、`copies.export` 和退出登录 |
| `PetalBook/LocalKeeper.swift` | 不用账户时那些页面的引擎 |
| `PetalBook/Places.swift` | 两个位置，以及页面当前属于哪一个 |
| `PetalBook/Reminders.swift` | 两个位置的提醒，交给系统显示 |
| `PetalBook/EngineNetwork.swift` | 引擎的请求，走系统的网络 |
| `PetalBook/FolderSaver.swift` | 询问文件存到哪里的系统窗口 |
| `PetalBook/AppScheme.swift` | 把页面的 `/device/api/…` 和 `/device/local/api/…` 交给对应的引擎 |

## 构建

```bash
scripts/engine.sh
```

编译 App 之前运行一次；`engine/` 或脚本改动后再运行一次。需要 Apple 芯片的 Mac 和 Xcode。Go 按脚本写明的版本从
go.dev 下载，并核对校验值；Core 用 `engine/go.mod` 里的版本。源码和 Xcode 相同，构建出的字节就相同。

换用更新的 Core：在 `engine/` 里运行
`go mod edit -replace petalbook.app/core=github.com/PetalBook-Official/PetalBook-Core@<commit>` 和
`go mod tidy`，再跑下面的测试。

## 需要知道的

- **所有账户共用一个目录：**`Library/Application Support/Engine`。每次启动都会标记它不进备份、首次解锁后可读。
  在里面新建的文件受到同样的保护。
- **只有一个引擎，属于当前登录的人。** App 启动时就打开，不等网络。换人登录时，前一个人的副本会删除；其中没有发送的
  内容留在设备上，等那个人回来。
- **不用账户的页面有自己的引擎和目录：**`Library/Application Support/Pages`，绝不放在 `Engine` 里，因此退出登录碰不到它。
  这些页面别处没有，所以目录进入设备自己的备份；只有 `state` 不进，引擎可以重新生成它。每次启动、引擎打开后以及离开 App 时都会标记这两处。
  本人打开这些页面之前，不会创建任何内容。
- **页面从那里转到账户时，那个引擎会暂停一次再继续：**输入的内容这时都已写进文件，账户的页面可以通过
  `/device/local/api/…` 读取。除了“已复制哪些内容”的记录，账户的页面不能在那里写入任何东西。
- **页面的请求原样交给它：**地址保持原来的写法，正文是原始字节，不带 Cookie 和凭据。只回答窗口里我们自己的页面。
  正文完整读完后才交给引擎；交出去的写入会执行到底，页面放弃请求或离开 App 时也一样。
- **退出登录从引擎开始。** 有内容没发送而又没有问过本人时，它会拒绝，这时什么都没有发生。选择导出时，先等页面交给引擎的写入都完成，再把文件写到 App 的
  目录里，由本人选择存放位置，App 再检查文件是否真的在那里，之后才删除；这个目录里的文件无论如何都会清掉。引擎在删除时
  会把服务器没有的内容再写一次：已经存好的文件夹里位置相同、内容相同的会去掉，其余的（不在列表里的空间，或之后才写入的）
  这时已经不在引擎里，也不在服务器上。它们放在 `EngineLeft` 里，App 结束后仍在，并且一直询问到存好为止：关掉窗口会再问
  一次，下次启动也会再问。
- **较新版本的 App 写下的内容，任何退出登录都不会删除，**带 `everything` 也一样：不管账户能不能打开，引擎都回答 `newer`，页面收到的就是这个词，什么都没有删除。
  这时可以退出登录并把内容全部留在设备上（`changes: 'leave'`，App 列出 `account.signOut.leave`）：登录状态照常结束，引擎只被关闭，不向它询问任何事，账户的目录保持原样。
  更新之后用同一账户登录，内容还在。记下待以后再做的退出登录如果得到 `newer`，不再重试：记录删掉。
  引擎能列出未发送内容时，`export` 在询问文件存到哪里之前就回答 `newer`。（列不出的副本，退出登录仍会拒绝，但要到询问之后。）
  账户打不开时盖住页面的那个 App 画面上也有同样的出路：“退出登录”，网页存储的内容也一并保留。
- **打开由较新版本保存的页面时，`places.open` 以 `newer` 拒绝，**页面保持不动。启动时本来就在那个位置的话没有页面可说，由 App 自己显示这句话。
- **钥匙串读不出来时**，无法确定是谁登录着，不能当作“没有人登录”。这时退出登录会在删除任何内容之前被拒绝，选“放弃”也一样，因为登录状态同样无法结束：
  可能有内容没发送、或者查不清楚时回答 `unsent`，否则回答 `failed`。只有引擎的目录是空的，才继续退出。
- **系统可能在后台收走 App 的窗口**，询问文件存到哪里的系统窗口也随之消失。这算作取消（`canceled`）：一切保持原样，页面还在，会在重新建立的窗口里再问一次。
- **指向已保留空间里文件的链接**由引擎回答，并像服务器的文件一样交给本人保存。
- **按流量计费的网络上，什么要等由引擎决定。** App 只在打开引擎时和网络变化时告诉它“现在按流量计费”，请求照常发出。
  这时空间的首次保存会等待（`waits_for_wifi`），改动照常收发，有人打开的附件照常下载。
- **导出的文件夹名带日期和时间。** 存到已有同名文件夹的位置会把它替换掉。
- **令牌只在内存里传递**，从不写入文件。App 的回答是四种之一：令牌、“首次解锁前读不到”、“服务器已结束这次登录”，
  或者现在没有。
- **进入后台时引擎立即暂停。** App 会向系统申请时间，直到进行中的工作结束。
- **不再持有的都会关闭：**引擎，以及应答的内容。迟到的应答或变化通知找不到接收者，不会出错。
- **Go 里的崩溃会让 App 退出。** 只有应答读取的部分由 Core 接住。
- **Go 启动时会改变 App 的当前目录**，从 `/` 变成 App 自己的目录。App 里的代码都不能依赖它。
- **引擎自带加密代码：**Go 的 TLS 和它所需的部分都在 App 里，没有用到引擎时也在。
  每次上传后，由所有者回答 Apple 关于加密的问题（[release.zh-CN.md](release.zh-CN.md#apple-关于加密的问题)）。
- **请求走 `URLSession`**，使用设备上的代理和证书设置。没有 Cookie，不写入磁盘，不跟随跳转。
- **警告和错误写进系统日志**（类别 `engine`）：只有 Core 固定的句子、编号和错误种类，没有标题、路径、地址或令牌；
  `engine/bind/log.go` 只放行指定的字段。
- **App 里的 `Licenses.txt`** 是库中所有组成部分的许可证。缺少任何一份，构建就会停止。

## 测试

```bash
cd engine && go test -race ./bind
```

`EngineTests` 和 App 的其他测试一起运行。需要服务器的几项在没有服务器时跳过。任何带离线副本接口的 PetalBook
服务器都可以；数据是编造的，停止时删除：

```bash
node tools/engine/server.mjs <服务器程序>
```

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBook -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

断网时必须做到的事，用真正的 App 和同一个服务器逐条检查，中途会杀掉 App。名称就是脚本里各条的名称：

```bash
xcodebuild build -project PetalBook.xcodeproj -scheme PetalBook -destination 'id=<模拟器>' DEV_ORIGIN=http://127.0.0.1:8097
```

```bash
node tools/engine/accept.mjs <模拟器> [read a b c d e f]
```

`e` 把引擎的目录放到一个单独的小磁盘上并写满，所以需要 macOS。带系统保存窗口的退出登录（先取消一次）是
`EngineUITests`，用同一个服务器和同一个构建：

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests -destination 'id=<模拟器>' -only-testing:PetalBookUITests/EngineUITests DEV_ORIGIN=http://127.0.0.1:8097
```

进入不用账户的页面再返回，以及中间看到的画面，由 `PlacesUITests` 检查并截图。需要一台没有安装过 App 的模拟器，不需要服务器：

```bash
xcrun simctl uninstall <模拟器> <App 的标识符>
xcodebuild test -project PetalBook.xcodeproj -scheme PetalBookUITests -destination 'id=<模拟器>' -only-testing:PetalBookUITests/PlacesUITests
```

## 测量结果

2026-12-25，Core `ed9c1f68`，Go 1.27.5。模拟器是 iPhone 18 Pro、iOS 27.3，运行在 Mac 上。

| | 没有引擎 | 有引擎 | 增加 |
|---|---|---|---|
| App 的程序文件，真机 Release，未签名 | 1.0 MB | 24.5 MB | 23.6 MB |
| 整个 App 压缩成 zip | 10.4 MB | 19.6 MB | 9.2 MB |
| 启动后的内存，Release，模拟器，没有打开引擎 | 22 MB | 29 到 30 MB | 7 到 8 MB |

无论是否打开引擎，Go 都随 App 启动，最后一行就是这部分。

保留一个有 2,000 篇、每篇 5 KB 的空间时的内存，在测试用的 App 里（Debug，模拟器），与打开之前相比：

| | 增加 |
|---|---|
| 打开后 | 2 MB |
| 获取第一份副本时的最高值（1.0 到 1.6 秒，来自同一台 Mac） | 20 到 23 MB |
| 10 秒后 | 10 到 14 MB |
| 读 50 次 0.9 MB 的页面并搜索 50 次之后 | 29 到 35 MB |

换成 Core `0c074677`（之后没有重新测量），并为崩溃报告保留 Go 的函数名之后，程序文件是 27.7 MB，zip 是 20.5 MB。

**没有测试：**真机，所以真机的内存、文件保护，以及 iOS 是否给足暂停的时间都没有测；`https` 服务器；真的从 Wi-Fi
切换到移动数据；获取副本途中 App 被系统终止。
