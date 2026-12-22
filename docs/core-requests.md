# Requests to Core and the server

[简体中文](core-requests.zh-CN.md)

What the iOS app needs changed elsewhere: what, why, and the shape hoped for.
Found on the iPhone 18 Pro simulator, iOS 27.2, with Core `dbefb82`; not yet
verified on a real device. [`m0/core-fixes.patch`](m0/core-fixes.patch) holds
the changes for 1 to 5 as tried in a copy of Core: with them the page looks as
in the "after" pictures, type checking passes, and so do the tests of the
keyboard shell, the viewport, the keyboard bar, the property panel and files.
The whole web test suite was not run, and no new tests are in the patch.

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

### 2. With the bar up, the page is squeezed to no width (blocks editing)

- **Where**: `web/src/components/editor/keyboardShell.ts`, `host`.
- **Why**: the width comes from the shell's parent, which is now a
  `display: contents` element and measures 0. Hidden until 1 is fixed.
- **Wanted**: take the nearest ancestor that has a box.

### 3. Date fields are too wide and too tall

- **Where**: `web/src/components/props/PropControls.tsx`; other
  `type="date"` fields probably need the same (audit, search, files, to-dos).
- **Why**: with its native appearance iOS lays the field out as `content-box`,
  so padding and border are added: 358 by 46 instead of 336 by 36.
- **Wanted**: `appearance: none`, best in the shared `Input`.

### 4. Property labels sit nearer the field above than their own

- **Where**: `web/src/components/editor/PropertyPanel.tsx`, one-column layout.
- **Why**: the label is at the top of a 24 px row whose pencil is centered, and
  the space between two properties is the same 4 px as within one.
- **Wanted**: center the label in its row; 4 px within a property, 12 px between.

### 5. The breadcrumb's name is above the middle of the bar

- **Where**: `web/src/components/files/Breadcrumbs.tsx`, `CrumbLink`.
- **Why**: touch gives links a least height of 44 px, and the text of this
  block link stays at its top.
- **Wanted**: center the text (the patch raises the line height on touch).

### 6. Text typed without a pause is not kept until the pause

- **Where**: `web/src/editor/saveController.ts`, `scheduleLocal`.
- **Why**: from the code, each edit restarts the 700 ms wait, so a person who
  types without pausing has no local copy of that run. Going to the background
  saves at once and lost nothing in the test. If the system ends the web
  process while the app is in front, the run is lost.
- **Wanted**: a longest wait as well, for example 2 seconds. Not in the patch.

## Server

### 7. The association file must list `webcredentials`

- **Where**: `/.well-known/apple-app-site-association` (native-sign-in §2.1).
- **Why**: the design lists the app for the callback and link paths. Apple's
  header for the `https` callback of `ASWebAuthenticationSession` says the host
  must be associated "using associated web credentials domains".
- **Wanted**: beside `applinks`, `"webcredentials": {"apps": ["TEAMID.bundle"]}`.

### 8. The private-use scheme is not needed on iOS

- **Where**: native-sign-in §4.3, the fallback for iOS.
- **Why**: the `https` callback exists from iOS 17.4 and the lowest version
  proposed for the app is 18.0.
- **Wanted**: drop `app.petalbook.ios:/callback` once the version is decided.
