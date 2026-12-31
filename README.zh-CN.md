# PetalBook iOS 版

[English](README.md)

iPhone 和 iPad 上的 PetalBook。

**状态：App 内置网页界面，并有原生导航，见 [`docs/shell-navigation.zh-CN.md`](docs/shell-navigation.zh-CN.md)。目前只有示例数据。**

## 本仓库的内容

一层薄的原生外壳，内容使用 PetalBook 自己的网页界面。界面来自
[PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core)，随 App 一起打包，只有数据来自服务器。

- **原生**：窄窗口的底部栏、返回、通知、系统分享、快速记录。
- **网页版**：其余全部，包括登录、页面和编辑器、页面列表、搜索、日历、设置。新功能只在网页版写一次，
  所有平台都能使用。只有某个界面在手机上确实不够好用时，才改为原生。

设计见 Core 的
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md)：
§7 是 App 与网页内容之间的约定，§8 是登录，§9.4 是手机端已决定和待决定的事项。

外壳的行为、iPad 布局和审核要求见 [`docs/shell.zh-CN.md`](docs/shell.zh-CN.md)。
给测试者的构建见 [`docs/test-build.zh-CN.md`](docs/test-build.zh-CN.md)。发布新版本见 [`docs/release.zh-CN.md`](docs/release.zh-CN.md)。
通过 Apple 登录见 [`docs/apple-sign-in.zh-CN.md`](docs/apple-sign-in.zh-CN.md)。

## 构建

`scripts/web.sh <Core 的路径>` 放入网页界面，`scripts/engine.sh` 放入引擎
（[`docs/engine.zh-CN.md`](docs/engine.zh-CN.md)）；编译 App 之前各运行一次。

## 接下来的工作

按顺序见 [`docs/plan.zh-CN.md`](docs/plan.zh-CN.md)。

## 许可

AGPL-3.0，与 Core 相同（见 `LICENSE`）。贡献条件与 Core 相同，见 `CONTRIBUTING.md`。
