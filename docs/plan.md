# The next work

[简体中文](plan.zh-CN.md)

In this order. How the app is to behave is in [`shell.md`](shell.md), the working
rules are in [`CONTRIBUTING.md`](../CONTRIBUTING.md).

## 1. The interface in the package, tried on a real iPhone

**The whole phone app rests on this, and it is not proven yet.** Branch
`feat/packaged-web`.

**Build:** make the interface with `npm run build` in Core's `web` folder and put it
into the test app. Register `petalbook://` with a `WKURLSchemeHandler` and open
`petalbook://app/`:

- Files of the interface are read from the app.
- `/api/…` is passed to the server by `URLSession`. The app keeps the cookies; the
  page cannot read them.
- HTML that the server returns is not shown in this window.

**Servers to test with:** Core's sample data (`npm ci`, then
`npm run dev:mock:accounts`; on a device see
[`m0-editor.md`](m0-editor.md#on-a-device)). It sets no cookie, does not answer
ranges, and never hangs. For those checks, and to compare uploads, use a small test
server that sets an `HttpOnly` cookie, answers ranges, returns the size and SHA-256
of what it received, and can stop answering on request.

**The nine checks, on a real iPhone:**

1. The interface opens; signing in, opening a page, editing and saving work. The
   cookie is sent and the page cannot read it.
2. Uploads of pictures and attachments. WebKit may lose a file's content under a
   scheme of its own ([bug 197237](https://bugs.webkit.org/show_bug.cgi?id=197237)).
   Try `FormData`, `Blob` and `ArrayBuffer`, each with a small file and one of about
   50 MB. Compare size and content with what the server received, and note the
   memory used.
3. Live updates (`EventSource`): whether it connects, whether messages arrive one by
   one or all at the end, and whether it recovers after the background.
4. Pictures, video (moving to another place in it, which needs ranges) and
   downloads. The test app does not handle downloads yet: `blob:` links do
   nothing, and a file that cannot be shown fails without a message. Record what
   happens. Also choose "Take Video" in a file field: the app has no text for the
   microphone permission and may be ended by the system.
5. `localStorage` and `IndexedDB`: whether they are still there after the app was
   closed and opened again.
6. What needs a secure address: copy and paste, pictures from the clipboard,
   `crypto.subtle`, service workers. Which of them do not work.
7. A canceled request, a connection lost halfway, and a network that is connected but
   never answers: what the page gets, whether it waits forever, whether anything
   crashes.
8. The web process ended by the system (`webViewWebContentProcessDidTerminate`): the
   page comes back in place, with no white screen.
9. Speed: from the tap on the icon to a visible page, against loading the same
   interface from an address. Five runs each; give the median.

**If one of them cannot be done, stop there** and write down what was tried. Do not
work around it: it changes the whole design, so it has to be known first.

**Result:** the branch, and `docs/packaged-web.md` with its Chinese version. Copy
these tables into it, fill them in, and put the conclusion at the top: it works, it
works with conditions (name them), or it does not work.

Device: … iOS: … Core: …

| # | Check | Works / does not / not tested | Evidence |
|---|---|---|---|
| 1 | Open, sign in, edit, save; cookie | | |
| 2 | Uploads (table below) | | |
| 3 | Live updates | | |
| 4 | Pictures, video, downloads | | |
| 5 | Storage after a restart | | |
| 6 | What needs a secure address | | |
| 7 | Canceled, cut off, no answer | | |
| 8 | Web process ended | | |
| 9 | Median start: package … s, address … s | | |

| Upload | Size sent | Size received | Same content | Most memory |
|---|---|---|---|---|
| `FormData`, small | | | | |
| `FormData`, about 50 MB | | | | |
| `Blob`, small | | | | |
| `Blob`, about 50 MB | | | | |
| `ArrayBuffer`, small | | | | |
| `ArrayBuffer`, about 50 MB | | | | |

## 2. The native navigation

Branch `feat/shell-navigation`. The parts of [`shell.md`](shell.md) that do not
depend on sign-in:

- **iPhone:** the bottom bar with Home, Search, New, Notifications and Me. Each tab
  keeps its place, and the bar gives way to the editor's bar while writing.
- **Top bar and back:** native, with the button at the top left and the swipe from the
  left edge. A dialog that is open in the page closes first.
- **iPad:** by the width of the window, a sidebar when wide and the iPhone layout when
  narrow. A change of size keeps the page, the place in it and unsaved text.
- **Transitions** are the system's own and follow Reduce Motion.

The contract with the web is §7 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md).
Where the web lacks something, leave the place for it in the app and add an entry to
[`core-requests.md`](core-requests.md).

**Not yet:** sign-in, push notifications, the share extension, quick capture (the
button New has its place already) and the app lock.

**Check:** the smallest and the largest iPhone and iPad; on the iPad full screen, half
and one third, in both orientations; light and dark; large text; VoiceOver reads every
button.

**Result:** the branch, the results of the checks, screenshots of each size, and a
recording from a real device: changing tabs, going back, opening the keyboard.

## After that

- **Sign-in** joins when Core has the shared views and the server has sign-in for
  apps.
- **Signed updates of the interface** come before the first App Store version.
- **An engine on the phone** waits for a measurement on a real iPhone: a Git library
  written in Go alone, with a space of real size (commit, history and sync; time and
  memory). It can be made at any time beside the tasks above.
