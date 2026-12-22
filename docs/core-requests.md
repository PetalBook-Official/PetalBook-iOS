# Requests to Core and the server

[简体中文](core-requests.zh-CN.md)

What the iOS app needs changed elsewhere: what, why, and the shape hoped for.
Found with Core `dbefb82`: 1 to 6 on the iPhone 18 Pro simulator, iOS 27.2,
and 9 to 21, except 17, on an iPhone 18 Pro Max, iOS 27.2.1. The fixes for 1 and 2 also
work on that iPhone. [`m0/core-fixes.patch`](m0/core-fixes.patch) holds
the changes for 1 to 5 as tried in a copy of Core: with them the page looks as
in the "after" pictures, type checking passes, and so do the tests of the
keyboard shell, the viewport, the keyboard bar, the property panel and files.
The whole web test suite was not run, and no new tests are in the patch.
The same changes are on Core's branch
[`fix/ios-web-view-editor`](https://github.com/PetalBook-Official/PetalBook-Core/tree/fix/ios-web-view-editor),
from `76b5d95`, for reference.

| Before | After |
|---|---|
| ![Keyboard, before](m0/keyboard-before.png) | ![Keyboard, after](m0/keyboard-after.png) |
| ![Page, before](m0/page-before.png) | ![Page, after](m0/page-after.png) |

## Core

### 1. The bar above the keyboard does not appear (blocks editing)

- **Where**: `web/src/hooks/use-visual-viewport.ts`, `keyboardOpen`.
- **Why**: when iOS scrolls the page to show the cursor, `window.innerHeight`
  shrinks with the keyboard. Measured: `visualViewport.height` 546,
  `innerHeight` 565, `documentElement.clientHeight` 874. The difference is 19,
  under the limit of 120, so the web decides there is no keyboard. Safari
  shrinks `innerHeight` in the same way on a test page (714 to 348), so the
  website is probably affected too. No setting of the web view avoids it.
- **Wanted**: compare with the larger of `innerHeight` and `clientHeight`.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 2. With the bar up, the page is squeezed to no width (blocks editing)

- **Where**: `web/src/components/editor/keyboardShell.ts`, `host`.
- **Why**: the width comes from the shell's parent, which is now a
  `display: contents` element and measures 0. It shows once the
  bar appears, which also happens at times without the fix for 1.
- **Wanted**: take the nearest ancestor that has a box.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 3. Date fields are too wide and too tall

- **Where**: `web/src/components/props/PropControls.tsx`; other
  `type="date"` fields probably need the same (audit, search, files, to-dos).
- **Why**: with its native appearance iOS lays the field out as `content-box`,
  so padding and border are added: 358 by 46 instead of 336 by 36.
- **Wanted**: `appearance: none`, best in the shared `Input`.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 4. Property labels sit nearer the field above than their own

- **Where**: `web/src/components/editor/PropertyPanel.tsx`, one-column layout.
- **Why**: the label is at the top of a 24 px row whose pencil is centered, and
  the space between two properties is the same 4 px as within one.
- **Wanted**: center the label in its row; 4 px within a property, 12 px between.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 5. The breadcrumb's name is above the middle of the bar

- **Where**: `web/src/components/files/Breadcrumbs.tsx`, `CrumbLink`.
- **Why**: touch gives links a least height of 44 px, and the text of this
  block link stays at its top.
- **Wanted**: center the text (the patch raises the line height on touch).
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 6. Text typed without a pause is not kept until the pause

- **Where**: `web/src/editor/saveController.ts`, `scheduleLocal`.
- **Why**: from the code, each edit restarts the 700 ms wait, so a person who
  types without pausing has no local copy of that run. Going to the background
  saves at once and lost nothing in the test. If the system ends the web
  process while the app is in front, the run is lost.
- **Wanted**: a longest wait as well, for example 2 seconds. Not in the patch.

### 9. Two menus on a selection

- **Where**: `web/src/components/editor/BubbleToolbar.tsx`, `SelectionBubble`.
- **Why**: on touch iOS shows its own menu (Cut, Copy, Paste) by a selection.
  On an iPhone it [covers the web's formatting bubble](m0/selection-menus.png).
  The bar above the keyboard already has bold, italic and link.
- **Wanted**: no bubble while the bar above the keyboard is up. While the keyboard
  is up only the bubble offers strikethrough and inline code, so add them to the
  bar first. Not in the patch.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

Items 10 to 21, except 17, are from use on an iPhone. Their causes are from reading the
code, not proven by a fix, and none is in the patch. The sample data runs on a
development server, which is slower than a release: check 13 and 14 again on a
release build.

### 10. In landscape the bar above the keyboard is in the side safe area

- **Where**: `web/src/components/editor/KeyboardBar.tsx`.
- **Why**: the bar has no `safe-area-inset-left` or `-right`, unlike the top
  bar. On an iPhone "+" starts 4 px from the edge, beside the Dynamic Island.
- **Wanted**: the same side padding as the top bar. A UI test of the app
  checks it.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 11. The page jumps each time the keyboard opens

- **Where**: `EditorSession.tsx` (the toolbar at the top gets `hidden`) and
  `keyboardShell.ts`.
- **Why**: when the keyboard is noticed, the toolbar at the top goes, the bar
  above the keyboard comes, and the page moves into a scroller of its own, all
  at once and while iOS moves the keyboard and pans the page.
- **Wanted**: the line that was tapped moves only as far as the keyboard needs,
  in one movement. The same when the keyboard closes.
- **Also when the phone turns while writing**: iOS takes the keyboard away and
  brings it back, so the two bars change places twice and the turn looks broken
  up. Wanted: keep the writing layout through the turn, and change it only when
  the keyboard stays closed.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 12. The button that closes the keyboard looks like iOS's own

- **Where**: `KeyboardBar.tsx`, the `ChevronDown` of `t.keyboardBar.done`.
- **Why**: the Pinyin keyboard has the same downward chevron, almost directly
  below, for more candidates.
- **Wanted**: another sign, for example a keyboard with a small downward arrow
  (iOS's `keyboard.chevron.compact.down`).
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 13. Some taps show nothing

- **Where**: for example the space switcher, `SpaceSwitcher.tsx`.
- **Why**: its button has a `hover:` style but no `active:` one, so a finger
  gets no answer; choosing a space changes the page with no transition.
- **Wanted**: a pressed state on everything that can be tapped, and a short
  transition when the space changes. Please check the other buttons too.

### 14. Opening a folder in the sidebar hitches

- **Where**: `AppSidebar.tsx`, `FolderItem` and `FolderBranch`.
- **Why**: only the chevron is animated. The rows appear at once, and the pages
  are asked for only then, so a placeholder comes first and its height changes
  when they arrive.
- **Wanted**: the chevron and the opening answer at once and move smoothly; the
  pages read ahead (on touch, or when the sidebar opens).

### 15. The blur at the top is in two pieces

- **Where**: `topBarStyles.ts` (`topBarFrame`) and the toolbar in
  `EditorSession.tsx`.
- **Why**: the two bars each have a `backdrop-blur`, and each blurs only what is
  behind itself, so [a line shows between them](m0/top-blur.png). In the same
  picture the buttons of the top bar are missing; the cause is unknown.
- **Wanted**: one blurred surface behind both bars. The app keeps the strip
  under the status bar plain.

### 16. In landscape the buttons of the top bar look uneven and heavy

- **Where**: `web/src/components/layout/topBarStyles.ts`, `topBarGroupItem` and
  `topBarButton`.
- **Why**: on touch each of the three view buttons is 44 by 30 px, beside
  square buttons of 36 px. From 640 px wide the square buttons also get a border,
  and those folded away in portrait come back.
- **Wanted**: keep the 44 px tap areas, but draw the chosen view's fill as
  narrow as the other buttons; no borders on a phone in landscape either.

### 17. The cursor is much taller than the text

- **Where**: `web/src/index.css`, the editor's body text, `line-height: 1.85`.
- **Why**: iOS draws the cursor as tall as the line, about 32 px beside text of
  17 px, and [it sticks out above the letters](m0/caret.png).
- **Wanted**: a smaller line height on a phone, for example 1.6, which also
  shows more of the page; or another way to keep the cursor near the text's
  height. Seen on the simulator; not tried.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 18. Many changes have no transition

- **Seen**: in use on an iPhone, much of the app changes in one step and feels
  abrupt. Items 11, 13 and 14 are cases of it.
- **From the code**: menus, dialogs, sheets and floating bars are animated.
  Sidebar folders open at once. The shared `Button` moves by 1 px when
  pressed, but not when it opens a menu; only its main (`default`) style also
  darkens. Sidebar rows and the keyboard bar have a pressed look; many other
  controls, such as the space switcher and the folder chevrons, have none.
- **Wanted**: one small set of durations and curves for the whole app, used for:
  - a press: an answer at once, on everything that can be tapped;
  - folding: sidebar folders, sections, properties;
  - changing what is shown: another space, another view, a placeholder giving
    way to its content;
  - lists: a row added, removed, moved or ticked off.
- **Limits**: short, about 150 to 250 ms; only opacity and transform where
  possible; never delays typing or a tap; off under `prefers-reduced-motion`.
- **Pages and entries**: the app has one web view and adds no transition between
  them, so a change of page belongs to the web too. The swipe back has iOS's own;
  do not animate that one again.

### 19. Comparing two drafts fills the screen (all platforms)

- **Where**: `web/src/components/editor/ConflictDialog.tsx`.
- **Why**: it shows both texts whole, each in a box of its own, and does not mark
  what differs. With a long page, a phone shows little else, and the reader has
  to find the difference.
- **Wanted**: show only the parts that differ, with a line or two around them
  and a count of what is left out; the whole texts one tap away; the choices
  always in view. The history already compares line by line (`RawDiff`).
  The desktop and the web site use the same dialog.

### 20. The format bar lags behind scrolling

- **Where**: `web/src/components/editor/BubbleToolbar.tsx`, all three
  `BubbleMenu`s.
- **Why**: Tiptap's menu is placed again only 60 ms after the last scroll event
  (`resizeDelay`), and each event restarts the wait. With the keyboard up,
  `forwardScroll` passes the inner scroller's events on to `window`, with the
  same wait.
- **Wanted**: follow the text on every frame, with the keyboard up or not (for
  example floating-ui's `autoUpdate`), or fade out while scrolling and come back
  after.
  With item 9 it is no longer needed on a phone while the keyboard is up.
- **State**: fixed on Core's branch `fix/phone-editor`; merged once seen on an iPhone ([plan](plan.md), task 2).

### 21. In the app it still feels like a web page

- **From the code**: Tailwind turns iOS's tap highlight off, so a control with no
  `active:` style has no pressed look of its own.
- **Wanted**, inside the app or on touch: our own pressed look everywhere
  (item 13); a long press on buttons, rows and labels selects no text, while
  text in pages stays selectable; the transitions of item 18.
- **The shell's part**: the bottom bar and the swipe back. The top bar stays the
  web's (item 25). Loading and errors stay Core's views
  ([`shell.md`](shell.md)).

### 22. One first launch for all the apps (design)

- **Where**: `docs/design/apps.md`; it says nothing about a first launch.
- **Why**: the desktop app opens a space on the computer at once, with no word
  about signing in, and the phones are about to get a page of their own. The
  owner wants the same on every platform.
- **Wanted**, written once in Core and followed by desktop, iOS and Android:
  - a welcome page with one main action, Sign in, to the official server, and
    nothing to choose or type about the server;
  - Use offline on the same page, small and set apart, wherever the app can hold
    a space of its own;
  - the same words, and the same behaviour when the network, the server or the
    engine fails: what is on the device can be read and written, and is sent
    later.
- **Each platform's own**: the look of its controls, and what only that system
  has. Signing in stays optional, as `native-sign-in.md` §2 says.
- **State**: accepted, with changes: welcome and sign-in are one view of Core's
  inside the app, so there is no Sign in button before it, and the small link
  reads "Use on this device without an account". See [`shell.md`](shell.md).

### 23. Public addresses must not come from the page's own

Found with Core `76b5d95`, by reading the code.

- **Where**: `window.location.origin` in `lib/mcpEndpoint.ts`,
  `settings/PublishingPanel.tsx`, `people/csvImport.tsx`,
  `admin/users/InvitesPanel.tsx`, `admin/TenantsPanel.tsx` and
  `admin/ProvidersSection.tsx`; `window.location.host` in `lib/orgHost.ts`;
  `window.location.href` in `pages/PrintPage.tsx`.
- **Why**: with the interface inside the app the page's address is
  `petalbook://app`, so an invitation, a published page, or the MCP address
  copied there opens nowhere.
- **Wanted**: one place that gives the server's public address, told by the server
  or the shell, and used for every address a person may copy or send.

### 24. Uploads: raw bytes only, and without progress

- **Where**: `web/src/api/client.ts`, `xhrFetch` and `send`.
- **Why**: measured on an iPhone ([`packaged-web.md`](packaged-web.md)): under
  the app's address `FormData` and `Blob` arrive empty with no error, and
  `XMLHttpRequest` sends no progress events.
- **Wanted**: keep sending `ArrayBuffer`, with a test that holds it so; when no
  progress comes, show that the upload is under way without a share of it.

### 25. A back button in the top bar of a phone

- **Where**: `components/layout/TopBar.tsx`; the contract in `apps.md` §7.
- **Why**: the app no longer has a top bar of its own: with it there were three rows at the top, and the title twice.
  Now the only way back on a phone is the swipe from the left edge, which nothing shows.
- **Wish**: with a shell on iOS or Android, a back button at the start of the top bar at every width. It first closes an
  open dialog, then goes back; none on the first page. The app has to know the same (the system's back, the shortcut):
  `back: 'none' | 'history' | 'web'` in `nav.bar`, and an event `nav.back`.

### 26. What the branch of the bottom bar still lacks

- **Where**: the branch `ui/bottom-bar` (`1ae9daf7`). The app follows its `nav.bar`, `nav.select` and `insets`.
- **Why**: it is without `fix/phone-editor`, so the text still vanishes when the keyboard opens (item 2). It conflicts
  with `main`, and once merged there are two sections numbered 7.5.
- **Wish**: merge both into it.

### 27. Keep the place when the window crosses 768 px

- **Where**: `pages/MePage.tsx`, `lib/navPlaces.ts`.
- **Why**: a window of an iPad becomes wide or narrow at any time. At Me, a wide window replaces the page with `/`, and
  a narrow one does not go back to it.
- **Wish**: a new width changes neither the page nor how far it is scrolled. Now an open page goes back to its top.

### 28. Safe areas

- **Where**: the top, left and bottom of `AppSidebar.tsx`; `SearchDialog.tsx`; the sign-in pages; side panels; the bar
  of the print view.
- **Why**: the app puts the web view under the status bar, as not every page leaves room for it. So nothing reaches
  behind the status bar, and the blur at the top is cut in two (item 15).
- **Wish**: `env(safe-area-inset-*)` in all of them. The app then gives the web view the whole window.

### 29. Details beside the system's own

- **No fade after a swipe back.** The system has already made the change; a second one flickers.
- **Settings on a phone with the arrow only**, not a cross as well.
- **The language and the accent color in `nav.bar`.** The web's language can differ from the system's, and the bar then
  does not match the page.
- **Every overlay's `data-slot` ends in `-overlay`**: otherwise the bar does not know that it has to go.
- **Call `theme.set`**: this branch of Core defines it and never uses it. With Dark chosen in the web on a light system,
  the bar stays light. The app handles it already.
- **The system's text size**: the text of the web does not follow it.
- **In the contract**: `insets.bottom` includes the bar and is 0 with the keyboard; iOS does not use `nav.changed` and
  refuses it as `unsupported`.

### 30. Pictures are not made smaller on an iPhone

- **Where**: `web/src/lib/imageCompress.ts`, `prepareImage`.
- **Why**: a picture of 5.5 MB went up unchanged on an iPhone ([`packaged-web.md`](packaged-web.md)), though Core writes
  a large one as WebP. The likely cause, not checked on the device: WebKit's canvas writes no WebP and gives a PNG
  instead, and then Core sends the original. Safari probably does the same.
  The original should also keep what the camera wrote into it, such as the place; not checked either.
- **Wish**: where no WebP comes back, JPEG for a JPEG. A PNG stays as it is, as it may have transparent parts.

### 31. An upload that is cut off cannot be taken up again

- **Where**: `web/src/api/exchange.ts`, and the server's `POST …/assets`.
- **Why**: about 18 s after a person leaves the app an upload stands still. After 55 s away it went on; two that were
  left for about two minutes were cut off ([`packaged-web.md`](packaged-web.md)). Core sends such an upload once more,
  from its start; that was not seen here, and what became of them is open. A video on a slow line takes longer than 18 s.
- **Wish**: uploads in parts that can be taken up again, on every platform. The other way is the app alone: a background
  `URLSession` that sends a file while the app is paused, which needs a new call in the contract. This is for Core and
  the owner to decide.

### 32. The memory a large upload takes

- **Where**: `web/src/api/client.ts`: the whole file becomes one `ArrayBuffer`.
- **Why**: for 150 MB the app went from 36 to 337 MB, twice the file, and the web process to 513 MB.
  WebKit's network process held another 148 MB, from before the upload, as the test had just fetched the file. iOS ends
  an app that takes much memory sooner when it is in the background.
- **Wish**: parts, as in item 31, would solve this too. In the app alone, `AppScheme.swift` could write the body to a
  file and send it from there, which may save one of the two copies; the other is WebKit's for as long as the request
  runs. Not tried.

## Server

### 7. The association file must list `webcredentials`

- **Where**: `/.well-known/apple-app-site-association` (native-sign-in §2.1).
- **Why**: the design lists the app for the callback and link paths. Apple's
  header for the `https` callback of `ASWebAuthenticationSession` says the host
  must be associated "using associated web credentials domains".
- **Wanted**: beside `applinks`, `"webcredentials": {"apps": ["TEAMID.bundle"]}`.
- **State**: accepted; it goes into native-sign-in §2.1. Passkeys in the app need it too.

### 8. The private-use scheme is not needed on iOS

- **Where**: native-sign-in §4.3, the fallback for iOS.
- **Why**: the `https` callback exists from iOS 17.4 and the lowest version
  proposed for the app is 18.0.
- **Wanted**: drop `app.petalbook.ios:/callback` once the version is decided.
- **State**: accepted; the lowest version is iOS 18, and the fallback goes from native-sign-in.
