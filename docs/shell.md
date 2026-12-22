# The native shell

[简体中文](shell.zh-CN.md)

What the app draws itself, around the web app. The bridge between the two is
§7 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md).

## First launch

The same on every platform; Core is to hold the rule
([request 22](core-requests.md)). On the phone:

- A native welcome page with one main action, **Sign in**, which goes to the
  official server. There is nothing to choose or type about the server.
- **Use offline** is there too, small and set apart, not beside Sign in as an
  equal. It comes only once the phone can hold spaces of its own.

## With an engine on the phone

The app is to carry its own engine, so that what is on the phone can be read and
written while the network or the server is down, and is sent later. How is open
(Core's `apps.md` §9.4): iOS cannot start the `git` program, so a pure-Go Git
library is measured on a real phone first. If it is not good enough, server
spaces sync through the server without Git. Until then the app needs the server,
and shows its own error screen without it.

## Navigation

- **Bottom bar (iPhone):** Home, Search, New (quick capture), Notifications, Me.
  Calendar and to-dos open from Home, so a new feature does not change the bar.
- **Back:** a native button at the top left, and the swipe from the left edge.
  Both go back one page within the tab, and at the tab's first page there is no
  button. A dialog or menu that is open in the page closes first.
- **Top bar:** native, with the back button and the page's title. The page's
  own actions stay in the web app at first.
- **Each tab keeps its place** when another tab is opened.
- **While writing,** the bottom bar gives way to the editor's bar above the
  keyboard.
- **One navigation only:** inside the app the web hides its own sidebar button
  and its own bell.
- **Loading, offline and errors** are native screens with a Retry button, never
  an empty web view.

## iPad

- The layout follows the width of the window, not the device: Split View, Stage
  Manager and rotation change it while the app runs.
- Wide: a sidebar instead of the bottom bar, the page beside it, and a page's
  text kept to a readable width. Narrow: the iPhone layout.
- Changing the size keeps the page, the place in it and unsaved text.
- Hardware keyboard shortcuts, the pointer, and drag and drop of files work.
- Checked at full screen, half and one third, in both orientations, on the
  smallest and the largest iPad.

## App Store review

Rules read on 2026-12-21; check them again before submitting.

| Rule | What the app needs |
|---|---|
| 4.2 Minimum functionality | More than a repackaged website: native navigation, quick capture, share sheet, notifications, app lock |
| 4.8 Login services | Sign in with Apple beside Google and GitHub |
| 5.1.1(v) Accounts | Deleting the account from inside the app |
| 1.2 User content | Filtering, reporting, blocking a person, and contact details |
| 3.1.1 Payments | Digital features sold in the app use in-app purchase |
| 5.1.1(i) Privacy | A privacy policy, linked in the app and in App Store Connect |
| 2.1 Review access | A demo account that works while the app is reviewed |
