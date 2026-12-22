# 接下来的工作

[English](plan.md)

App 应有的行为见 [`shell.zh-CN.md`](shell.zh-CN.md)，工作规则见 [`CONTRIBUTING.md`](../CONTRIBUTING.md)。
任务 1 至 4 互不依赖：从任务 1 开始，编译或运行时可以穿插做其他任务。每个任务从 `main` 新建分支，单独提交 PR。

**已完成**：界面包含在 App 中，在真 iPhone 上有条件可行（[`packaged-web.zh-CN.md`](packaged-web.zh-CN.md)）。

## 1. 原生导航

分支 `feat/shell-navigation`。实现 [`shell.zh-CN.md`](shell.zh-CN.md) 中不依赖登录的部分：

- **iPhone**：底部栏包含首页、搜索、新建、通知、我的。每个标签保留自己的位置；编辑时，底部栏让位给编辑工具栏。
- **顶部栏和返回**：原生，包括左上角的按钮和从左边缘右滑。页面中有打开的对话框时，先关闭它。
- **iPad**：取决于窗口宽度，宽时用侧边栏，窄时用 iPhone 布局。改变大小时保留页面、阅读位置和未保存的文字。
- **只有一套导航**：网页版的所有窄屏幕也将使用同样的底部栏（首页、搜索、新建、通知、我的）。在 App 内，网页会隐藏自己的底部栏；
  两边的名称和顺序保持一致。
- **过渡动画**使用系统自带的，并遵循“减弱动态效果”。

与网页的约定见 Core 的
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md) §7。
网页还缺少的部分，先在 App 中留好位置，并写入 [`core-requests.zh-CN.md`](core-requests.zh-CN.md)。

**暂不包括**：登录、推送通知、分享扩展、快速记录（“新建”按钮先占好位置）、应用锁。

**检查**：最小和最大的 iPhone 与 iPad；iPad 全屏、二分之一、三分之一，横屏和竖屏；浅色和深色；大字号；
VoiceOver 能读出每个按钮。

**交付**：分支、检查结果、各种尺寸的截图，以及一段真机录屏：切换标签、返回、打开键盘。

## 2. 在 iPhone 上验证 Core 的键盘修复

Core 的分支 `fix/phone-editor` 包含[需求](core-requests.zh-CN.md)第 1 至 5、9 至 12、17 和 20 项的修复。
它们只在浏览器中测试过，在真 iPhone 上确认之后才会合并。

- 把该分支原样构建到 App 中（`scripts/web.sh`），不使用 `docs/m0/core-fixes.patch`。运行 `PetalBookUITests` 中的全部编辑器测试。
- 然后在 iPhone 上逐项检查：正确、有问题或未测，并附截图或录屏。覆盖竖屏和横屏、英文和拼音、短页面和长页面。
- 只有人能判断的内容（键盘弹出时页面是否跳动、工具栏是否平稳跟随）请录屏，方便查看。

**交付**：在 PR 说明中列出各项结果，并写明 Core 的提交。不修改 Core，有问题时写清楚现象。

## 3. 在 iPhone 上测量纯 Go 的 Git 库

手机能否有引擎取决于这项测量，因为 iOS 不能启动 `git` 程序。

- 在 `tools/engine-measurement/` 中建一个小的测试 App 或测试目标，使用纯 Go 的 Git 库（首选 go-git），
  通过 `gomobile bind` 或 C 静态库为 iOS 构建。不放进正式的 App。
- 使用生成的空间，不使用任何人的真实页面：1,000 个页面、2,000 次提交；10,000 个页面、20,000 次提交；
  两者各再加 200 张 2 MB 的图片。
- 测量以下操作的耗时和最高内存：首次克隆；打开空间；修改一处后检查文件状态；提交一个页面；读取一个页面的历史；
  拉取并合并 50 次提交；推送一次提交。每项五次，取中位数。Git 服务器放在 Mac 上。
- 之后在 Mac 上对手机写出的仓库运行 `git fsck`，不能有任何错误。
- 记录这个库让 App 增大多少，以及 iOS 在提交或拉取途中暂停 App 时会怎样。

**交付**：`docs/engine-measurement.md` 及中文版，包含表格，并在开头写明是否够用。有做不到的，停下来说明。

## 4. 打包测试中尚未覆盖的部分

iPad；iPhone 完全没有网络且不接数据线；在选择文件时“拍摄视频”（App 需要先加上麦克风权限说明）；粘贴图片；
保存下载的文件并再次打开；网页进程被结束后，长页面中的位置。下载失败时需要有提示。
结果补充到 [`packaged-web.zh-CN.md`](packaged-web.zh-CN.md)。

`https` 和真正的服务器，等登录接入时再测。

## 之后

- **登录**：等 Core 完成共用界面、服务器支持 App 登录后接入。
- **带签名的界面更新**：在第一个 App Store 版本之前完成。
- **手机上的引擎**：任务 3 有结果之后再设计。
