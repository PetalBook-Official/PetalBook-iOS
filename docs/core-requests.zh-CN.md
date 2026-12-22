# 给 Core 和服务器的需求

[English](core-requests.md)

iOS App 需要其他仓库修改的内容：要什么、为什么、希望的形状。
使用 Core `dbefb82` 发现：第 1 至 6 项在 iPhone 18 Pro 模拟器（iOS 27.2）上，第 9 至 21 项（第 17 项除外）在
iPhone 18 Pro Max（iOS 27.2.1）真机上。第 1、2 项的改法在这台 iPhone 上同样有效。
[`m0/core-fixes.patch`](m0/core-fixes.patch) 包含第 1 至 5 项的改法，已在 Core 的副本中试过：
页面效果如“修改后”截图，类型检查通过，键盘外壳、视口、键盘工具栏、属性面板和文件的测试通过。
没有运行网页版的全部测试，补丁中也没有新增测试。
相同的改动也放在 Core 的分支
[`fix/ios-web-view-editor`](https://github.com/PetalBook-Official/PetalBook-Core/tree/fix/ios-web-view-editor)
上，基于 `76b5d95`，供参考。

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
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 2. 工具栏出现后，页面宽度被压为零（影响编辑，必须修）

- **位置**：`web/src/components/editor/keyboardShell.ts` 的 `host`。
- **原因**：宽度取自外壳的父元素，而它现在是 `display: contents`，量得的宽度为 0。工具栏一出现就会这样；即使没有修好第 1 项，有时也会出现。
- **希望**：取最近的、有实际尺寸的上级元素。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 3. 日期框过宽且过高

- **位置**：`web/src/components/props/PropControls.tsx`。其他 `type="date"` 的输入框可能也需要
  （审计、搜索、文件、待办）。
- **原因**：使用系统外观时，iOS 按 `content-box` 计算，额外加上内边距和边框：应为 336×36，实际为 358×46。
- **希望**：`appearance: none`，最好放在共用的 `Input` 中。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 4. 属性名称离上一个输入框更近，离自己的反而更远

- **位置**：`web/src/components/editor/PropertyPanel.tsx` 的单列布局。
- **原因**：名称位于 24 px 行的顶部，而铅笔图标居中；两个属性之间与属性内部的间距同为 4 px。
- **希望**：名称在行内居中；属性内部 4 px，属性之间 12 px。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 5. 面包屑的名称偏高

- **位置**：`web/src/components/files/Breadcrumbs.tsx` 的 `CrumbLink`。
- **原因**：触屏上链接的最小高度为 44 px，而这个块级链接的文字停在顶部。
- **希望**：文字垂直居中（补丁的做法是在触屏上加大行高）。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 6. 不停顿地输入时，停顿之前没有本地副本

- **位置**：`web/src/editor/saveController.ts` 的 `scheduleLocal`。
- **原因**：从代码看，每次输入都会重新开始 700 毫秒的等待，所以连续输入的这一段没有本地副本。
  进入后台时会立即保存，测试中没有丢字。如果 App 在前台时系统结束网页进程，这一段会丢失。
- **希望**：再加一个最长等待时间，例如 2 秒。补丁中不含此项。

### 9. 选中文字时出现两个菜单

- **位置**：`web/src/components/editor/BubbleToolbar.tsx` 的 `SelectionBubble`。
- **原因**：触屏上，iOS 会在选区旁显示自己的菜单（剪切、复制、粘贴）。在 iPhone 上，它
  [盖住了网页的格式条](m0/selection-menus.png)。键盘上方的工具栏已有加粗、斜体和链接。
- **希望**：键盘上方的工具栏出现时，不再显示格式条。目前键盘弹出时，只有格式条提供删除线和行内代码，
  所以要先把它们加进工具栏。补丁中不含此项。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

第 10 至 21 项（第 17 项除外）来自 iPhone 上的实际使用。原因是从代码中看出的，没有通过修复来证实，补丁中也都不包含。
示例数据运行在开发服务器上，比正式版本慢，第 13、14 项请在正式构建上再确认一次。

### 10. 横屏时，键盘上方的工具栏进入了侧边安全区

- **位置**：`web/src/components/editor/KeyboardBar.tsx`。
- **原因**：工具栏没有使用 `safe-area-inset-left` 和 `-right`，而顶部栏有。在 iPhone 上，“+”离屏幕边缘只有
  4 px，位于灵动岛旁。
- **希望**：左右留白与顶部栏一致。App 的 UI 测试会检查这一点。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 11. 每次弹出键盘，页面都会跳一下

- **位置**：`EditorSession.tsx`（顶部的工具栏变为 `hidden`）和 `keyboardShell.ts`。
- **原因**：网页发现键盘弹出后，顶部的工具栏消失，键盘上方的工具栏出现，页面改在内部区域滚动。这些同时发生，
  而此时 iOS 正在移动键盘和页面。
- **希望**：点中的那一行只移动键盘所需的距离，并且一次到位。收起键盘时也一样。
- **编辑时旋转屏幕也有同样的问题**：iOS 会先收起键盘，再重新弹出，两条工具栏因此互换两次，旋转过程显得割裂。
  希望：旋转期间保持编辑时的布局，只有键盘确实收起后才切换。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 12. 收起键盘的按钮与 iOS 自带的按钮相似

- **位置**：`KeyboardBar.tsx` 中 `t.keyboardBar.done` 的 `ChevronDown`。
- **原因**：拼音键盘用同样的向下箭头表示展开更多候选词，而且几乎就在它的正下方。
- **希望**：换一个图标，例如键盘加向下的小箭头（iOS 的 `keyboard.chevron.compact.down`）。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 13. 有些点击没有反馈

- **位置**：例如空间切换器 `SpaceSwitcher.tsx`。
- **原因**：按钮只有 `hover:` 样式，没有 `active:` 样式，手指按下时没有反应；选择空间后，页面直接切换，没有过渡。
- **希望**：所有可点的地方都有按下状态，切换空间时有短暂的过渡。请同时检查其他按钮。

### 14. 在侧边栏展开文件夹时会卡一下

- **位置**：`AppSidebar.tsx` 的 `FolderItem` 和 `FolderBranch`。
- **原因**：只有箭头有动画。各行直接出现，而且此时才开始读取页面，所以先出现占位条，读取完成后高度又变化。
- **希望**：点击后箭头和展开立即响应，过程平滑；提前读取页面（手指按下时，或侧边栏打开时）。

### 15. 顶部的模糊分成了两截

- **位置**：`topBarStyles.ts`（`topBarFrame`）和 `EditorSession.tsx` 中的工具栏。
- **原因**：两条栏各有一个 `backdrop-blur`，各自只模糊自己背后的内容，所以[中间有一条分界线](m0/top-blur.png)。
  同一张图中，顶部栏的按钮也没有显示，原因未知。
- **希望**：两条栏共用一个模糊背景。状态栏下方的区域由 App 保持纯色。

### 16. 横屏时，顶部栏的按钮大小不一，显得笨重

- **位置**：`web/src/components/layout/topBarStyles.ts` 的 `topBarGroupItem` 和 `topBarButton`。
- **原因**：触屏上，三个视图按钮各为 44×30 px，而旁边的按钮是 36 px 的方形。宽度达到 640 px 后，
  方形按钮还会显示边框，竖屏时收起的按钮也会重新出现。
- **希望**：保留 44 px 的点按区域，但选中视图的底色画得与其他按钮一样窄；手机横屏时也不显示边框。

### 17. 光标比文字高出很多

- **位置**：`web/src/index.css` 中编辑器正文的 `line-height: 1.85`。
- **原因**：iOS 按整行的高度画光标，约 32 px，而文字约 17 px，所以[光标高出文字一大截](m0/caret.png)。
- **希望**：手机上减小行高，例如 1.6，这样每屏也能多显示一些内容；或用其他办法让光标接近文字的高度。
  在模拟器上看到，还没有试过改法。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 18. 很多变化没有过渡动画

- **现象**：在 iPhone 上使用时，很多界面一步就变过去，显得生硬。第 11、13、14 项都是其中的例子。
- **从代码看**：菜单、对话框、底部面板和浮动栏有动画。侧边栏的文件夹会直接展开。共用的 `Button` 按下时移动 1 px，
  用来打开菜单时不移动；只有主要样式（`default`）还会变深。侧边栏的行和键盘上方的工具栏有“按下”样式；
  其他很多控件没有，例如空间切换按钮和文件夹的展开箭头。
- **希望**：整个应用使用同一组时长和曲线，用于：
  - 按下：所有可以点的地方立即有反馈；
  - 展开和收起：侧边栏文件夹、分区、属性；
  - 切换内容：切换空间、切换视图、占位内容换成真实内容；
  - 列表：条目新增、删除、移动、勾选完成。
- **限制**：时间要短，约 150 至 250 ms；尽量只改变透明度和位移；不能拖慢输入和点按；
  系统开启“减弱动态效果”（`prefers-reduced-motion`）时关闭。
- **页面和入口之间**：App 只有一个网页，切换时不加动画，所以这部分也由网页负责。右滑返回使用 iOS 自带的动画，
  请不要再加一次。

### 19. 对比两份草稿时，内容会占满屏幕（所有平台）

- **位置**：`web/src/components/editor/ConflictDialog.tsx`。
- **原因**：对话框把两份文字全部显示出来，各占一个框，也不标出哪里不同。页面较长时，手机屏幕几乎被占满，
  用户还要自己找差异。
- **希望**：默认只显示有差异的部分，前后各保留一两行，并说明省略了多少；点一下可以查看完整内容；
  选择按钮始终可见。历史记录中已有逐行对比（`RawDiff`）。桌面版和网站使用同一个对话框。

### 20. 滚动时，悬浮格式条跟不上

- **位置**：`web/src/components/editor/BubbleToolbar.tsx` 中的三个 `BubbleMenu`。
- **原因**：Tiptap 的菜单在最后一次滚动事件 60 ms 之后才重新定位（`resizeDelay`），
  每次滚动事件都会重新计时。键盘弹出时，`forwardScroll` 会把内层滚动转发给 `window`，等待时间相同。
- **希望**：无论键盘是否弹出，都逐帧跟随文字（例如使用 floating-ui 的 `autoUpdate`）；或者滚动时淡出，停下后再出现。完成第 9 项后，手机上键盘弹出时就不再需要它。
- **状态**：已在 Core 的分支 `fix/phone-editor` 中修复；在 iPhone 上确认后合并（[计划](plan.zh-CN.md)任务 2）。

### 21. 在 App 里仍然像网页

- **从代码看**：Tailwind 已关闭 iOS 自带的点按高亮，所以没有 `active:` 样式的控件，按下时没有自己的“按下”效果。
- **希望**（在 App 内或触屏上）：所有控件都有我们自己的“按下”样式（第 13 项）；长按按钮、列表行和标签时
  不会选中文字，页面正文仍可选择；加上第 18 项的过渡动画。
- **外壳负责的部分**：底部栏和右滑返回。顶部栏仍由网页提供（第 25 项）。
  加载和出错仍使用 Core 的界面（[`shell.zh-CN.md`](shell.zh-CN.md)）。

### 22. 所有 App 使用同一套首次启动流程（设计）

- **位置**：`docs/design/apps.md`，目前没有写首次启动。
- **原因**：桌面版首次启动会直接打开本机空间，没有提到登录；手机端即将有自己的欢迎页。所有者要求各平台统一。
- **希望**：在 Core 中只写一次，桌面、iOS 和 Android 都照此实现：
  - 欢迎页只有一个主要操作“登录”，连接官方服务器，没有任何需要选择或填写的服务器信息；
  - 同一页提供“离线使用”，字号较小、位置分开；凡是能保存自己空间的 App 都提供；
  - 使用相同的文案；断网、服务器或引擎出现故障时，行为也相同：设备上已有的内容仍可阅读和编辑，之后再发送。
- **各平台自己决定**：控件的外观，以及该系统特有的功能。登录仍然不是必需的，与 `native-sign-in.zh-CN.md` §2 一致。
- **状态**：已接受，但有改动：欢迎和登录合为 App 内的同一个界面，由 Core 提供，之前没有单独的“登录”按钮；
  字号较小的链接改为“不使用账号，仅在此设备使用”。见 [`shell.zh-CN.md`](shell.zh-CN.md)。

### 23. 公开链接不能取自网页自己的地址

在 Core `76b5d95` 中读代码发现。

- **位置**：使用 `window.location.origin` 的 `lib/mcpEndpoint.ts`、`settings/PublishingPanel.tsx`、
  `people/csvImport.tsx`、`admin/users/InvitesPanel.tsx`、`admin/TenantsPanel.tsx` 和
  `admin/ProvidersSection.tsx`；使用 `window.location.host` 的 `lib/orgHost.ts`；使用 `window.location.href` 的 `pages/PrintPage.tsx`。
- **原因**：界面包含在 App 中时，网页的地址是 `petalbook://app`，在那里复制的邀请链接、公开页面或 MCP 地址都打不开。
- **希望**：由一个地方给出服务器的公开地址（由服务器或外壳告知），凡是用户可能复制或发送的地址都用它。

### 24. 上传：只用原始字节，而且没有进度

- **位置**：`web/src/api/client.ts` 的 `xhrFetch` 和 `send`。
- **原因**：在 iPhone 上实测（[`packaged-web.zh-CN.md`](packaged-web.zh-CN.md)）：在 App 的地址下，`FormData` 和 `Blob`
  到达时是空的，而且不报错；`XMLHttpRequest` 不发送进度事件。
- **希望**：继续发送 `ArrayBuffer`，并用测试固定下来；收不到进度时，只显示“正在上传”，不显示比例。

### 25. 手机顶部栏里的返回按钮

- **位置**：`components/layout/TopBar.tsx`；约定见 `apps.md` §7。
- **原因**：App 不再有自己的顶部栏，否则顶部会叠三条，标题重复。现在手机上只能从左边缘右滑返回，看不到入口。
- **希望**：外壳为 iOS 或 Android 时，任何宽度下都在顶部栏开头显示返回按钮。先关闭打开的对话框，再后退；在第一页不显示。
  App 需要知道同样的状态（系统返回、快捷键）：在 `nav.bar` 中加上 `back: 'none' | 'history' | 'web'`，并增加事件 `nav.back`。

### 26. 底部栏分支还缺的部分

- **位置**：分支 `ui/bottom-bar`（`1ae9daf7`）。App 按它的 `nav.bar`、`nav.select` 和 `insets` 实现。
- **原因**：它不包含 `fix/phone-editor`，所以打开键盘后正文仍会消失（第 2 项）；它与 `main` 有冲突，合并后会有两个 §7.5。
- **希望**：把两者都合并进去。

### 27. 窗口跨过 768 px 时保留位置

- **位置**：`pages/MePage.tsx`、`lib/navPlaces.ts`。
- **原因**：iPad 的窗口可以随时变宽或变窄。在“我的”变宽时，页面被替换为 `/`；再变窄时回不到“我的”。
- **希望**：宽度变化既不改变页面，也不改变滚动位置。现在打开的页面会回到顶部。

### 28. 安全区

- **位置**：`AppSidebar.tsx` 的顶部、左侧和底部；`SearchDialog.tsx`；登录页；侧边面板；打印预览的工具栏。
- **原因**：App 目前把网页放在状态栏下方，因为不是每个页面都为它留位置。因此内容无法延伸到状态栏后面，顶部模糊也断开（第 15 项）。
- **希望**：这些地方都使用 `env(safe-area-inset-*)`。之后 App 会让网页铺满整个窗口。

### 29. 与系统配合的细节

- **右滑返回后不再淡入。** 系统已经完成了切换，网页再淡入一次会闪烁。
- **设置在手机上只留箭头**，不再同时显示叉号。
- **`nav.bar` 带上语言和主题色。** 网页的语言可以与系统不同，此时底部栏的文字会与页面不一致。
- **每个覆盖层的 `data-slot` 都以 `-overlay` 结尾**，否则底部栏不知道要让开。
- **调用 `theme.set`**：Core 的这个分支定义了它，但没有使用。在网页里选“深色”而系统是浅色时，底部栏仍是浅色。App 已能处理。
- **系统的字体大小**：网页的文字没有跟随它。
- **约定中写明**：`insets.bottom` 包含底部栏，键盘弹出时为 0；iOS 不使用 `nav.changed`，会以 `unsupported` 拒绝。

### 30. 图片在 iPhone 上不会缩小

- **位置**：`web/src/lib/imageCompress.ts` 的 `prepareImage`。
- **原因**：在 iPhone 上，5.5 MB 的图片原样发出（[`packaged-web.zh-CN.md`](packaged-web.zh-CN.md)），而 Core 本应把大图转成 WebP。
  可能的原因（没有在设备上检查）：WebKit 的 canvas 不能写 WebP，只给出 PNG，Core 于是上传原图。Safari 应该也一样。
  原图应该还保留相机写入的信息，例如拍摄地点，同样未检查。
- **希望**：得不到 WebP 时，JPEG 图片改用 JPEG。PNG 保持原样，因为它可能有透明部分。

### 31. 上传中断后不能接着传

- **位置**：`web/src/api/exchange.ts`，以及服务器的 `POST …/assets`。
- **原因**：离开 App 约 18 秒后，上传会停住。离开 55 秒的能接着传；离开约两分钟的两次都中断了
  （[`packaged-web.zh-CN.md`](packaged-web.zh-CN.md)）。Core 会把这样的上传从头重发一次；这里没有看到重发，最后怎样也不清楚。
  网络较慢时，传一段视频会超过 18 秒。
- **希望**：分段上传，中断后可以接着传，所有平台通用。另一种做法只改 App：用后台 `URLSession` 在 App 暂停时继续发送文件，
  但约定里要增加一个调用。由 Core 和所有者决定。

### 32. 上传大文件占用的内存

- **位置**：`web/src/api/client.ts`：整个文件变成一个 `ArrayBuffer`。
- **原因**：上传 150 MB 时，App 从 36 MB 升到 337 MB，增加了文件的两倍；网页进程最高 513 MB。
  WebKit 的网络进程另外占 148 MB，上传前就有，那时测试刚取来这个文件。
  App 在后台时，占用内存越多，越容易被 iOS 结束。
- **希望**：第 31 项的分段上传也能解决这个问题。只改 App 的话，`AppScheme.swift` 可以先把内容写入文件再发送，
  也许能省去两份中的一份；另一份由 WebKit 持有，直到请求结束。没有试过。

## 服务器

### 7. 关联文件需要列出 `webcredentials`

- **位置**：`/.well-known/apple-app-site-association`（native-sign-in §2.1）。
- **原因**：设计中只为回调和链接路径列出了 App。Apple 的头文件说明，`ASWebAuthenticationSession`
  的 `https` 回调要求域名通过 web credentials 与 App 关联。
- **希望**：在 `applinks` 之外加上 `"webcredentials": {"apps": ["TEAMID.bundle"]}`。
- **状态**：已接受，将写入 native-sign-in §2.1。App 内的通行密钥也需要它。

### 8. iOS 不需要私有方案

- **位置**：native-sign-in §4.3 中 iOS 的回退方式。
- **原因**：`https` 回调从 iOS 17.4 开始支持，而 App 建议的最低版本为 18.0。
- **希望**：最低版本确定后，删去 `app.petalbook.ios:/callback`。
- **状态**：已接受。最低版本为 iOS 18，native-sign-in 将删去这种回退方式。
