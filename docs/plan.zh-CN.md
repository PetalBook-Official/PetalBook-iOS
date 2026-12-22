# 接下来的工作

[English](plan.md)

按以下顺序进行。App 应有的行为见 [`shell.zh-CN.md`](shell.zh-CN.md)，工作规则见
[`CONTRIBUTING.md`](../CONTRIBUTING.md)。

## 1. 在真 iPhone 上验证“界面包含在 App 中”

**整个手机版都建立在这个做法上，但它尚未得到证实。** 分支 `feat/packaged-web`。

**做法**：在 Core 的 `web` 目录运行 `npm run build` 生成界面，放进测试 App。用 `WKURLSchemeHandler` 注册
`petalbook://`，打开 `petalbook://app/`：

- 界面文件从 App 中读取。
- `/api/…` 由 `URLSession` 转发给服务器。cookie 由 App 保存，网页无法读取。
- 服务器返回的 HTML 不在这个窗口中显示。

**测试用的服务器**：Core 的示例数据（先运行 `npm ci`，再运行 `npm run dev:mock:accounts`；真机上的步骤见
[`m0-editor.zh-CN.md`](m0-editor.zh-CN.md#在真机上测试)）。它不设置 cookie，不支持 Range 请求，也不会停止响应。
这些检查以及上传内容的对比，请使用一个小型测试服务器：能设置 `HttpOnly` cookie、支持 Range 请求、
返回所收到内容的大小和 SHA-256，并能按要求停止响应。

**九项检查，均在真 iPhone 上进行：**

1. 界面能打开；能登录、打开页面、编辑和保存。cookie 会随请求发送，而网页读不到它。
2. 上传图片和附件。在自定义地址下，WebKit 可能丢失文件内容
   （[bug 197237](https://bugs.webkit.org/show_bug.cgi?id=197237)）。分别用 `FormData`、`Blob`、`ArrayBuffer`
   发送小文件和约 50 MB 的文件，与服务器收到的大小和内容对比，并记录内存占用。
3. 实时更新（`EventSource`）：能否连上；消息是逐条到达还是最后一起到达；从后台返回后能否恢复。
4. 图片、视频（拖动进度，需要 Range 请求）和下载。测试 App 尚未处理下载：点 `blob:` 链接没有反应，无法显示的
   文件会失败且没有提示，请记录实际情况。另外在选择文件时试一次“拍摄视频”：App 缺少麦克风权限说明，可能被
   系统终止。
5. `localStorage` 和 `IndexedDB`：关闭 App 再打开后是否还在。
6. 需要安全地址的功能：复制粘贴、剪贴板中的图片、`crypto.subtle`、Service Worker。哪些不能用。
7. 请求被取消、传输中途断网、已连接网络但始终没有响应：网页得到什么，是否一直等待，是否崩溃。
8. 网页进程被系统结束后（`webViewWebContentProcessDidTerminate`）：页面原地恢复，不出现白屏。
9. 速度：从点图标到看见页面，与从网址加载同一界面相比。各测五次，取中位数。

**如果有一项做不到，就停在那里**，写明试过什么，不要绕过去：这会改变整体设计，需要先知道。

**交付**：分支，以及 `docs/packaged-web.md` 和它的中文版。把下面的表格复制过去填写，结论写在最前面：
可行、有条件可行（列出条件），或不可行。

设备：… iOS：… Core：…

| # | 检查项 | 可以 / 不行 / 未测 | 证据 |
|---|---|---|---|
| 1 | 打开、登录、编辑、保存；cookie | | |
| 2 | 上传（见下表） | | |
| 3 | 实时更新 | | |
| 4 | 图片、视频、下载 | | |
| 5 | 重新打开后的存储 | | |
| 6 | 需要安全地址的功能 | | |
| 7 | 取消、中断、没有响应 | | |
| 8 | 网页进程被结束 | | |
| 9 | 启动时间中位数：App 内 … 秒，网址 … 秒 | | |

| 上传方式 | 发送大小 | 收到大小 | 内容一致 | 最高内存 |
|---|---|---|---|---|
| `FormData`，小文件 | | | | |
| `FormData`，约 50 MB | | | | |
| `Blob`，小文件 | | | | |
| `Blob`，约 50 MB | | | | |
| `ArrayBuffer`，小文件 | | | | |
| `ArrayBuffer`，约 50 MB | | | | |

## 2. 原生导航

分支 `feat/shell-navigation`。实现 [`shell.zh-CN.md`](shell.zh-CN.md) 中不依赖登录的部分：

- **iPhone**：底部栏包含首页、搜索、新建、通知、我的。每个标签保留自己的位置；编辑时，底部栏让位给编辑工具栏。
- **顶部栏和返回**：原生，包括左上角的按钮和从左边缘右滑。页面中有打开的对话框时，先关闭它。
- **iPad**：取决于窗口宽度，宽时用侧边栏，窄时用 iPhone 布局。改变大小时保留页面、阅读位置和未保存的文字。
- **过渡动画**使用系统自带的，并遵循“减弱动态效果”。

与网页的约定见 Core 的
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md) §7。
网页还缺少的部分，先在 App 中留好位置，并写入 [`core-requests.zh-CN.md`](core-requests.zh-CN.md)。

**暂不包括**：登录、推送通知、分享扩展、快速记录（“新建”按钮先占好位置）、应用锁。

**检查**：最小和最大的 iPhone 与 iPad；iPad 全屏、二分之一、三分之一，横屏和竖屏；浅色和深色；大字号；
VoiceOver 能读出每个按钮。

**交付**：分支、检查结果、各种尺寸的截图，以及一段真机录屏：切换标签、返回、打开键盘。

## 之后

- **登录**：等 Core 完成共用界面、服务器支持 App 登录后接入。
- **带签名的界面更新**：在第一个 App Store 版本之前完成。
- **手机上的引擎**：先在真 iPhone 上测量一个纯 Go 的 Git 库，使用真实大小的空间（提交、历史、同步的耗时和内存）。
  这项测量可以随时与上面的任务同时进行。
