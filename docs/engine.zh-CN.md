# App 里的引擎

[English](engine.md)

Core 的手机引擎（`client/phone`）把选定的空间保留在设备上，没有网络也能阅读。App 以库的形式带着它。
**目前还没有任何地方用到它：**没有开关，界面的请求不会到它那里，也不会在后台获取内容。

| 位置 | 内容 |
|---|---|
| `engine/bind` | 很薄的 Go 层：引擎、调用和应答都是编号，其余都是字符串和字节 |
| `engine/lib` | 同样的内容，写成 C 函数 |
| `scripts/engine.sh` | 把库构建到 `vendor-engine/`，不提交进仓库 |
| `PetalBook/Engine.swift` | Swift 这一侧：`Engine`、`Engine.Body` |
| `PetalBook/EngineLife.swift` | 数据目录，以及进后台时的暂停 |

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
- **令牌只在内存里传递**，从不写入文件。App 的回答是四种之一：令牌、“首次解锁前读不到”、“服务器已结束这次登录”，
  或者现在没有。
- **进入后台时引擎立即暂停。** App 会向系统申请时间，直到进行中的工作结束。
- **不再持有的都会关闭：**引擎，以及应答的内容。迟到的应答或变化通知找不到接收者，不会出错。
- **Go 里的崩溃会让 App 退出。** 只有应答读取的部分由 Core 接住。
- **Go 启动时会改变 App 的当前目录**，从 `/` 变成 App 自己的目录。App 里的代码都不能依赖它。
- **引擎自带加密代码：**Go 的 TLS 和它所需的部分都在 App 里，没有用到引擎时也在。上传带引擎的版本之前，
  向 Apple 的加密声明要由所有者重新决定。
- **请求走 Go 自己的网络代码**，不是系统的，所以不使用设备上设置的代理。

## 测试

```bash
cd engine && go test -race ./bind
```

`EngineTests` 和 App 的其他测试一起运行。其中两项需要服务器，没有时跳过。任何带离线副本接口的 PetalBook
服务器都可以；数据是编造的，停止时删除：

```bash
node tools/engine/server.mjs <服务器程序>
```

```bash
TEST_RUNNER_ENGINE_SERVER=http://127.0.0.1:8097 xcodebuild test -project PetalBook.xcodeproj -scheme PetalBook -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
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

**没有测试：**真机，所以真机的内存、文件保护，以及 iOS 是否给足暂停的时间都没有测；`https` 服务器；附件；
获取副本途中 App 被系统终止。
