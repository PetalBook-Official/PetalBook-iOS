# 界面包含在 App 中

[English](packaged-web.md)

**有条件可行。** 在 iPhone 上做过的检查，除了用 `FormData` 或 `Blob` 上传之外全部通过。
没有试过的，写在表格和[没有覆盖的](#没有覆盖的)里。

条件：

1. **上传必须用原始字节**（`ArrayBuffer`），Core 现在就是这样。`FormData` 和 `Blob` 到服务器时是空的，网页却以为成功了。
2. **服务器上的文件由 App 自己下载。** WebKit 自带的下载不接受这个地址（“unsupported URL”，在模拟器上看到）。App 拦下跳转，
   用转发所有 `/api` 请求的同一个 `URLSession` 取回文件，再打开系统的保存窗口。`blob:` 下载照常可用。下载失败时，测试版还没有提示。
3. **没有 Service Worker。** Core 没有用到它。
4. **网页收不到上传进度。** 在这里 `XMLHttpRequest` 不发送进度事件，进度条会停着不动。
5. **Core 不能用网页自己的地址拼公开链接**，否则会以 `petalbook://app` 开头。见[需求第 23、24 项](core-requests.zh-CN.md)。

设备：iPhone 18 Pro Max。iOS：27.2.1。Core：`76b5d95`，未改动，其中还没有键盘工具栏的修复。

| # | 检查项 | 可以 / 不行 / 未测 | 证据 |
|---|---|---|---|
| 1 | 打开、登录、编辑、保存；cookie | 可以 | UI 测试：登录，在页面里打字；草稿到达服务器（`PUT`，200），重新启动后文字还在。要正常编辑，还需要 Core 的键盘修复，见表格下方。服务器设置的 `HttpOnly` cookie 随请求发回；`document.cookie` 为空，网页也看不到 `Set-Cookie` |
| 2 | 上传（见下表） | 原始字节可以；`FormData` 和 `Blob` 不行 | 测试服务器收到的大小和 SHA-256 |
| 3 | 实时更新 | 可以 | 每秒一条，共五条，逐条到达（晚 0 至 0.16 秒）。在后台 40 秒，iOS 暂停了 App；回来后，错过的消息一次补齐，新消息继续到达。（更早的一次没能做完：手机自己锁屏了。）服务器断开 10 秒后，网页自动重连，报出最后收到的一条，测试服务器随即发送其后的消息；Core 自己的实时更新不一定会这样续传 |
| 4 | 图片、视频、下载 | 可以；下载由 App 完成（条件 2） | 一张图片；60 秒的视频能播放，0.16 秒内跳到第 50 秒并继续播放，使用 Range 请求；两次 300 KB 的下载，内容一致，直到系统的保存窗口；真正存到某处：未测。从链接打开服务器返回的 HTML 时变成文件，在框架里则是空白。在选择文件时“拍摄视频”：未测，App 还没有麦克风权限说明 |
| 5 | 重新打开后的存储 | 可以 | 结束 App 再打开，`localStorage` 和 `IndexedDB` 的值都不变 |
| 6 | 需要安全地址的功能 | 可以，Service Worker 除外 | `isSecureContext` 为真。复制文字、读取剪贴板、复制图片和 `crypto.subtle` 都可用。`navigator.serviceWorker` 不存在。把图片粘贴进页面：未测 |
| 7 | 取消、中断、没有响应 | 可以；手机完全没有网络：未测 | 取消：立即得到 `AbortError`，App 也放开请求；200 个请求在 0 至 24 毫秒后取消，没有造成问题。传输中断或服务器消失：立即得到 `TypeError`。没有响应或只有一半：60 秒后得到 `TypeError`，这是 `URLSession` 的时限。打开飞行模式并关闭 Wi-Fi 后，手机仍会经数据线连到 Mac，所以这种情况要拔掉线再测 |
| 8 | 网页进程被结束 | 可以 | UI 测试：启动 20 秒后结束进程，0.4 秒后自动回到同一页面。长页面中的位置：未测 |
| 9 | 启动时间中位数：App 内 0.44 秒，网址 1.12 秒 | 可以 | 见下表 |

| 上传方式 | 发送大小 | 收到大小 | 内容一致 | 最高内存 |
|---|---|---|---|---|
| `FormData`，小文件 | 20,000 | 0 | 否 | 15 MB |
| `FormData`，约 50 MB | 50,000,000 | 0 | 否 | 15 MB |
| `Blob`，小文件 | 20,000 | 0 | 否 | 15 MB |
| `Blob`，约 50 MB | 50,000,000 | 0 | 否 | 15 MB |
| `ArrayBuffer`，小文件 | 20,000 | 20,000 | 是 | 15 MB |
| `ArrayBuffer`，约 50 MB | 50,000,000 | 50,000,000 | 是 | 160 MB |

内存指 App 自己的进程，每次上传前为 15 MB。网页进程也会保存这份文件，但不计在内。

| 启动，毫秒 | 1 | 2 | 3 | 4 | 5 | 中位数 |
|---|---|---|---|---|---|---|
| App 内 | 495 | 532 | 328 | 443 | 356 | **443** |
| 网址 | 1143 | 1027 | 1126 | 1064 | 1122 | **1122** |

从 App 进程启动时算起（不是手指点图标的时刻），到第一个可以使用的页面出现为止；每次先结束 App，两种方式轮流测。
网址指同一 Wi-Fi 下的服务器，不用缓存；经过互联网会更慢。
在其他检查中，App 内方式另有两次单独的启动，用了 810 和 567 毫秒。

换上 Core 的分支 `fix/ios-web-view-editor`（`eea2a22`）后，编辑器自己的 UI 测试（长页面、选字替换、旋转）在 iPhone 上以这种方式也通过。
没有这些修复时，页面会像[需求第 2 项](core-requests.zh-CN.md)那样被压窄。

## 通过 Core 的界面上传

把一张图片、一段视频和一个超过 100 MB 的文件放进页面，由 Core 自己的代码上传到真正的 PetalBook 服务器（带账号，
页面上传上限从 10 MiB 调到 200 MiB），经手机热点用明文 `http` 连接。iPhone 18 Pro Max，iOS 27.2.1；
界面来自 Core `170775e1`，服务器使用它自己指定的 Core `ffe25cde`。

| 文件 | 结果 | App 最高内存 | 网页进程最高内存 |
|---|---|---|---|
| 图片，5.5 MB | 存下的内容一致，**没有缩小**（[需求第 30 项](core-requests.zh-CN.md)） | 60 MB | 361 MB |
| 视频，23 MB | 存下的内容一致 | 93 MB | 346 MB |
| 文件，150 MB | 存下的内容一致，用时 3 秒 | 337 MB | 513 MB |

每次上传前，App 占 36 MB，网页进程约 210 MB，与文件大小无关。文件已经在 WebKit 的网络进程里：三次分别为 148、10 和 27 MB。
每种只传了一次。

**上传途中离开 App**：上传 150 MB 的文件，限速 1.5 MB/s，用打开“设置”的方式离开：

| 离开时间 | 结果 |
|---|---|
| 55 秒 | 继续传了 18 秒，停住 37 秒，回来后自动接着传。存下的内容一致 |
| 127 秒 | 继续传了 18 秒，然后停住。回来 0.3 秒后中断 |
| 没有记录到回来 | 继续传了 18 秒，然后停住。离开 117 秒后中断 |

**中断的两次最后怎样，还不清楚。** 收不到响应、而同一个服务器仍有回应时，Core 会自动重发一次上传。
127 秒那次，到半分钟后为另一项检查重新启动 App 为止，没有看到第二次上传，也没有看到结果；没有查看页面显示了什么。
最后一次，App 离开后没有再报告任何内容；可能已被 iOS 结束，但没有找到相应记录。

**中断的原因也不清楚。** `URLSession` 在 60 秒没有数据时会放弃；Core 发现设备休眠过，也会结束进行中的请求，
但这条规则没有结束 55 秒那次。见[需求第 31、32 项](core-requests.zh-CN.md)。

文件不是在系统的窗口里选的：测试 App 直接把它交给网页的文件输入框，因为那个窗口会显示手机主人的文件。

## 做法

[`AppScheme.swift`](../PetalBook/AppScheme.swift) 提供 `petalbook://app/`：界面文件来自 App，`/api/…` 通过 `URLSession` 发往服务器。
不跟随重定向，cookie 留在 App 内，服务器的响应既不作为页面显示，也不在框架里显示。在这些检查中，
网页没有发出 `Origin`、`Referer` 或 `Sec-Fetch-Site`；如果有 `Origin`，会换成服务器的地址，`Cookie` 和 `Referer` 会去掉。

## 重做一遍

```sh
(cd ../PetalBook-Core/web && npm ci)
scripts/web.sh ../PetalBook-Core         # 把 Core 的网页构建到 vendor-web/
mkdir ../results                         # 放在仓库之外
swift tools/packaged-web/video.swift ../results/video.mp4
(cd ../PetalBook-Core/web && npm run dev:mock:accounts)   # 另开一个窗口
node tools/packaged-web/server.mjs ../results --host
```

`--host` 会让同一局域网访问示例数据：只在可信的网络中使用，用完就停。把 `DEV_ORIGIN` 设为这台 Mac 的 5180 端口。
启动 App 时加 `-PBPath "/probe/?run=all"`（或 `run=cut`，然后停止并重新启动服务器），或运行 `PackagedWebUITests`。结果写进 `results.jsonl`。
`-PBDirect YES` 从网址加载同样的内容，`-PBTimeStart YES` 报告启动时间。这些只存在于 Debug 版本。

上传需要一个 PetalBook 服务器和其中的测试账号。服务器只在 Mac 本机监听，前面的代理只响应一台设备。
代理与设备之间是明文 `http`，网络上可以看到密码和会话：只用专门新建的账号，只在可信的网络中使用。

```sh
tools/uploads/files.sh ../files
node tools/uploads/server.mjs ../results ../files --listen <Mac 的地址> --only <设备的地址>
TEST_RUNNER_PB_UPLOAD_PASSWORD=… xcodebuild test … -only-testing:PetalBookUITests/UploadUITests DEV_ORIGIN=http://<Mac 的地址>:5181
```

`results.mjs` 核对存下的内容，`memory.mjs` 读取 Instruments 的记录，用法都写在文件开头。
**离开 App 的检查不要用 UI 测试**：在 UI 测试中 iOS 不会暂停 App，上传会一直继续。先把“自动锁定”设为“永不”，
等 `results.jsonl` 中出现 `upload began` 再离开：

```sh
xcrun devicectl device process launch --device <id> --terminate-existing -- app.petalbook.ios \
  -PBUpload large.bin -PBUploadAs away.bin -PBUploadRate 1500000 -PBUploadUser … -PBUploadPassword …
xcrun devicectl device process launch --device <id> com.apple.Preferences   # 离开
xcrun devicectl device process launch --device <id> app.petalbook.ios       # 回来
```

## 没有覆盖的

- `https`、`Secure` cookie 和互联网：全部在局域网内用明文 `http`。对真正的 PetalBook 服务器只试了登录、新建页面和上传；
  编辑用的是 Core 的示例数据。
- 在系统窗口或照片图库中选择文件，以及上传在后台中断后最后怎样、页面显示什么。
- iPad。
- 表格中写明“未测”的部分。
