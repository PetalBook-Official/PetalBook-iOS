# PetalBook iOS 版

[English](README.md)

iPhone 和 iPad 上的 PetalBook。

**状态：尚未开始写代码。**

## 本仓库的内容

只有原生 App。页面编辑器使用 PetalBook 自己的网页编辑器，显示在 WebView 中，
来自 [PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core)。

设计见 Core 的
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md)：
§7 是 App 与网页内容之间的约定，§8 是登录，§9.4 是手机端已决定和待决定的事项。

## 现在可以开始的部分

- 页面外围的原生界面：导航、页面列表、搜索、设置、应用锁，先使用假数据。
- WebView 中的网页编辑器：键盘、键盘上方的工具栏、文字选择。
- 在真 iPhone 上测量一个纯 Go 的 Git 库，使用真实大小的空间（提交、历史、同步的耗时和内存）。
  结果决定手机上的本地空间如何实现。

登录和真实数据需等待服务器提供 App 登录；接口约定确定后会在此处附上链接。

## 许可

AGPL-3.0，与 Core 相同（见 `LICENSE`）。贡献条件与 Core 相同，见 `CONTRIBUTING.md`。
