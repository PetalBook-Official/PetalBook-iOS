# PetalBook iOS 版

[English](README.md)

iPhone 和 iPad 上的 PetalBook。

**状态：正在测试 WebView 中的网页编辑器，见 [`docs/m0-editor.zh-CN.md`](docs/m0-editor.zh-CN.md)。**

## 本仓库的内容

一层薄的原生外壳，内容使用 PetalBook 自己的网页版，
来自 [PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core)。

- **原生**：底部导航、登录、通知、系统分享、快速记录、应用锁。
- **网页版**：其余全部，包括页面和编辑器、页面列表、搜索、日历、设置。新功能只在网页版写一次，
  所有平台都能使用。只有某个界面在手机上确实不够好用时，才改为原生。

设计见 Core 的
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md)：
§7 是 App 与网页内容之间的约定，§8 是登录，§9.4 是手机端已决定和待决定的事项。

外壳的行为、iPad 布局和审核要求见 [`docs/shell.zh-CN.md`](docs/shell.zh-CN.md)。

## 现在可以开始的部分

- 首先，在真 iPhone 上测试 WebView 中的网页编辑器：键盘、键盘上方的工具栏、文字选择、滚动。
  这是最大的风险。
- 原生外壳：导航、快速记录、应用锁，先使用假数据。
- 在真 iPhone 上测量一个纯 Go 的 Git 库，使用真实大小的空间（提交、历史、同步的耗时和内存）。
  结果决定手机上的本地空间如何实现。

登录和真实数据需等待服务器提供 App 登录；接口约定确定后会在此处附上链接。

## 许可

AGPL-3.0，与 Core 相同（见 `LICENSE`）。贡献条件与 Core 相同，见 `CONTRIBUTING.md`。
