# 给 Core 和服务器的需求

[English](core-requests.md)

iOS App 需要其他仓库修改的内容：要什么、为什么、希望的形状。
在 iPhone 18 Pro 模拟器（iOS 27.2）上使用 Core `dbefb82` 发现，**未在真机验证**。
[`m0/core-fixes.patch`](m0/core-fixes.patch) 包含第 1 至 5 项的改法，已在 Core 的副本中试过：
页面效果如“修改后”截图，类型检查通过，键盘外壳、视口、键盘工具栏、属性面板和文件的测试通过。
没有运行网页版的全部测试，补丁中也没有新增测试。

| 修改前 | 修改后 |
|---|---|
| ![键盘，修改前](m0/keyboard-before.png) | ![键盘，修改后](m0/keyboard-after.png) |
| ![页面，修改前](m0/page-before.png) | ![页面，修改后](m0/page-after.png) |

## Core

### 1. 键盘上方的工具栏不出现（影响编辑，必须修）

- **位置**：`web/src/hooks/use-visual-viewport.ts` 的 `keyboardOpen`。
- **原因**：iOS 为显示光标而滚动页面时，`window.innerHeight` 会随键盘一起缩小。
  实测 `visualViewport.height` 为 546，`innerHeight` 为 565，`documentElement.clientHeight` 为 874。
  差值 19 小于界限 120，网页因此判断没有键盘。Safari 在测试页上也同样缩小（714 变为 348），
  所以网站很可能也受影响。WebView 没有设置可以避免它。
- **希望**：与 `innerHeight` 和 `clientHeight` 中较大的一个比较。

### 2. 工具栏出现后，页面宽度被压为零（影响编辑，必须修）

- **位置**：`web/src/components/editor/keyboardShell.ts` 的 `host`。
- **原因**：宽度取自外壳的父元素，而它现在是 `display: contents`，量得的宽度为 0。第 1 项修好后才会显现。
- **希望**：取最近的、有实际尺寸的上级元素。

### 3. 日期框过宽且过高

- **位置**：`web/src/components/props/PropControls.tsx`。其他 `type="date"` 的输入框可能也需要
  （审计、搜索、文件、待办）。
- **原因**：使用系统外观时，iOS 按 `content-box` 计算，额外加上内边距和边框：应为 336×36，实际为 358×46。
- **希望**：`appearance: none`，最好放在共用的 `Input` 中。

### 4. 属性名称离上一个输入框更近，离自己的反而更远

- **位置**：`web/src/components/editor/PropertyPanel.tsx` 的单列布局。
- **原因**：名称位于 24 px 行的顶部，而铅笔图标居中；两个属性之间与属性内部的间距同为 4 px。
- **希望**：名称在行内居中；属性内部 4 px，属性之间 12 px。

### 5. 面包屑的名称偏高

- **位置**：`web/src/components/files/Breadcrumbs.tsx` 的 `CrumbLink`。
- **原因**：触屏上链接的最小高度为 44 px，而这个块级链接的文字停在顶部。
- **希望**：文字垂直居中（补丁的做法是在触屏上加大行高）。

### 6. 不停顿地输入时，停顿之前没有本地副本

- **位置**：`web/src/editor/saveController.ts` 的 `scheduleLocal`。
- **原因**：从代码看，每次输入都会重新开始 700 毫秒的等待，所以连续输入的这一段没有本地副本。
  进入后台时会立即保存，测试中没有丢字。如果 App 在前台时系统结束网页进程，这一段会丢失。
- **希望**：再加一个最长等待时间，例如 2 秒。补丁中不含此项。

## 服务器

### 7. 关联文件需要列出 `webcredentials`

- **位置**：`/.well-known/apple-app-site-association`（native-sign-in §2.1）。
- **原因**：设计中只为回调和链接路径列出了 App。Apple 的头文件说明，`ASWebAuthenticationSession`
  的 `https` 回调要求域名通过 web credentials 与 App 关联。
- **希望**：在 `applinks` 之外加上 `"webcredentials": {"apps": ["TEAMID.bundle"]}`。

### 8. iOS 不需要私有方案

- **位置**：native-sign-in §4.3 中 iOS 的回退方式。
- **原因**：`https` 回调从 iOS 17.4 开始支持，而 App 建议的最低版本为 18.0。
- **希望**：最低版本确定后，删去 `app.petalbook.ios:/callback`。
