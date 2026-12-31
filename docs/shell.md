# The native shell

[简体中文](shell.zh-CN.md)

What the app does itself, around the interface that comes from Core. The bridge
between the two is §7 of Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md).
Where another document here says otherwise, this page holds. **To verify** marks
what is not proven; the next work is in [`plan.md`](plan.md).

## What is Core's, what is the app's

| Core, the same in every app | This app |
|---|---|
| Welcome, sign-in, and the transition before a provider's page | The system's sign-in sheet, passkeys, Sign in with Apple |
| Loading, no connection, errors, "sign in again", "update the app" | One message, for the case that the interface does not start |
| Pages, editor, lists, search, settings, the top bar with its back button, the sidebar of a wide window | Bottom bar, the swipe back |
| The rules for what counts as connected, and time limits | Carrying requests, and reporting how one failed |
| All words, colors and motion times | Keeping and renewing the sign-in; notifications, share sheet, quick capture. An app lock comes later, once the app is stable |

The app builds no sign-in, welcome, loading or connection view of its own. Its
one message is: "PetalBook could not start. Restart the app, or install it
again. Your pages are not affected."

## The interface is in the app

The app contains Core's complete web interface and opens it at
`petalbook://app/`. Only data comes from the server. A `WKURLSchemeHandler`
carries the requests, because iOS allows no handler for `https`:

- `/api/…` goes to the official server.
- `/device/api/…` goes to the engine of the place that is shown, where the build has one
  ([`engine.md`](engine.md)).
- Everything else is a file of the interface.

For safety:

- No redirect is followed, and no answer of `/api` is shown as a page or a frame.
  It can be saved as a file.
- The app holds the session cookie and the sign-in's tokens; the page cannot
  read them.
- Only `petalbook://app`, in the top frame, may call the bridge, and only for
  pages that came from the device.
- Links to other sites, and public pages, open in the browser.

Proven on a real iPhone, with conditions ([`packaged-web.md`](packaged-web.md)):

- Uploads send raw bytes; WebKit loses the content of `FormData` and `Blob` under a
  scheme of its own. The page gets no upload progress.
- The app downloads the server's files itself.
- Addresses that a person copies or sends come from the server, never from the page.

## Updates of the interface

A newer interface can arrive in the background and is used at the next start,
never under an open page. The app checks its signature with a key built into the
app, refuses an older version, and returns to the last good one if a new one does
not start.

**On iOS an update only corrects what is already there:** faults, wording, looks,
speed. New features wait for the App Store version, because guideline 2.5.2
forbids adding them by download. iOS therefore has an update line of its own. The
app works fully without updates, and they can be turned off for iOS.

## Sign-in

- **It happens in the app**, on Core's page: the address, then a mailed code or the
  password.
- **The system's sheet** (`ASWebAuthenticationSession`) **opens only for a
  third-party provider or an organization's single sign-on**, after Core's
  transition that names the destination. It returns by an `https` callback; there
  is no private scheme for it. Closing it leads back to the step before, with the
  address kept.
- **Passkeys** use the system's own sheet. They and the callback need the
  `webcredentials` association ([request 7](core-requests.md)).
- **The page is told what became of it, not how.** The tokens, the secret of a sign-in,
  a provider's code and its verifier stay in the app, and every request of the page to
  `/api/app` and `/oauth` is refused.
- **What stays on the device:** the refresh token and the device's id in the keychain,
  after the first unlock and for this device only. The access token is in memory.
- **Only the server ends a sign-in.** No connection, a time limit and an error of the
  server sign nobody out. When the server ends it, the page asks for a new sign-in and
  nothing is deleted.
- **Signing out** asks the server to revoke the token and, without waiting for it, clears
  the cookies, what the page stored, caches, and files that were fetched or wait to be
  kept. Of text that no server has the page asks first: when some stays
  (`keep: true`) the page's storage is left as it is, else all of it goes. Without a connection the token waits, for nothing
  else, until it can be revoked. A sign-out that is cut off goes on at the next start;
  where it cannot go on yet, text that no server has is kept.
- **Where spaces are kept on the device**, signing out also says what becomes of the
  changes in them that are not sent (`changes`). `discard` deletes only what the person
  was shown: anything else is answered `unsent`, and nothing is deleted. The app lists
  `account.signOut.everything`: `everything: true`, beside `discard` alone, is for a
  person who was told that nothing can be shown, and also deletes an account whose
  database is damaged. It holds for that one call and is never noted. What a newer version of
  the app wrote is the exception: no sign-out deletes it, this one neither, and it is answered
  `newer` (docs/engine.md). A person who chose
  to delete is signed out even when the engine fails for another reason, and the app
  deletes what is left later, as `discard`.
- **When somebody else signs in**, what the person before left in the page is cleared in
  the same way, also when the app was ended in between. What the page could not clear is
  cleared at the next start.
- **Known limit:** when somebody signs in again, the answer to it is lost, and there is no
  connection for more than 55 seconds after that, they have to sign in once more. No text
  is lost. The server does not let the old token live on for it: whoever held that token
  would get the new sign-in.
- **An app that was deleted and installed again** starts signed out and revokes the token
  it finds.
- **Apple:** test builds use Apple's web page in the system's sheet, the App Store
  version Apple's native sheet.

## The opening

At a cold start the mark opens on the brand's magenta and stands until the page says
`app.shown` (Core's `docs/design/apps.md` §7.10; `PetalBook/Opening.swift`).

![A cold start in light, dark and on an iPad](opening/starts.png)

[Recording](opening/cold-start.mp4)

- The system's launch screen before it has the same ground and no mark.
- It goes by itself ten seconds after the start, and when the app's own message
  "The page could not be loaded." comes. A page whose process ends is loaded again,
  and the mark waits for that load, within the same ten seconds. At the limit nothing
  is waited for, not even the end of the mark's own motion.
- The system's log has each step at debug level, in the categories `opening` and
  `places`. Lines that all come late mean that the main thread was busy.
- An interface that never says `app.shown` is covered for those ten seconds: the Core
  in `vendor-web` must have it.
- The launch screen's color is a second entry in the assets, `Launch`. The system shows
  its numbers as if they were Display P3, so with `#be185d` in both the ground changed
  visibly at the first frame. **To verify** on real devices: all of this was measured in
  simulators with iOS 27.3. A start by the test runner on an iPad in landscape showed the
  numbers unchanged.
- In light mode the clock turns dark for about 0.1 s as the launch screen goes, and white
  again. The app's own status bar style does not change that.

## First launch

Welcome and sign-in are one view, from Core ([request 22](core-requests.md)).
There is nothing to choose or type about the server. A small link, "Use on this
device without an account", comes only once the phone has an engine, and so does
the question whether to keep the personal space on the device.

## Two places

The pages with an account and those on this device alone are two places
(Core's `docs/design/apps.md` §6.8; `PetalBook/Places.swift`), where the build has the
engine.

- **One page at a time.** Each place has a web storage of its own, so a sign-out clears
  nothing of the other. In the place without an account nothing is sent to a server, and
  the interface is told of no call that has to do with an account.
- **From one to the other** the opening's ground comes over the page, and the next page
  begins under the opening as at a cold start. A place that cannot be opened leaves the
  page as it is.
- **The account goes on** while the other place is shown: its sign-in is renewed, and its
  engine sends what waits.
- **The next start begins in the place that was used last.** If its pages cannot be opened
  then, the account's page comes.

## Reminders

The page hands over the whole list of its place (`reminders.set`, Core's
`docs/design/apps.md` §7.2; `PetalBook/Reminders.swift`), and the system shows the
notices, also when the app does not run.

- **The 60 soonest of both places** are given to the system, which keeps 64. The rest
  follows with the next list, or when the app comes to the front.
- **The lists** are in `Library/Application Support/Reminders`, in no backup. A sign-out
  deletes the account's.
- **A notice** has the to-do's title and the name of its space, as the page sends them.
  A locked screen shows them as the person's setting for previews says.
- **Permission** is asked once: after a time was set, or, for [pushed notices](#pushed-notices), when the account's page is up.
- **A tap** opens the to-do's place at its page, also when it starts the app.

## Pushed notices

The server has Apple bring notices to an app that is closed (Core's `docs/api.md`, "Push", and `docs/design/apps.md` §7.2;
`PetalBook/Pushing.swift`, the extension in `PetalBookNotices/`, what both use in `PetalBookPush/`).

- **Apple carries no words of the person's.** A notice has a sentence for its group; who and what are sealed for this device. The
  extension opens them and puts them in. Whatever goes wrong leaves the notice as it came.
- **The keys** are made for each sign-in, on the device, in a keychain group that the app shares with the extension and that holds
  nothing else. A sign-out destroys them and takes the pushed notices away, without a network.
- **The extension** has no engine, no interface, no server address and no right to the app's own keychain group
  (`scripts/check-archive.py` checks this).
- **A silent push** takes away what was read on another device.
- **With the account's page in front,** nothing is shown, and the page is told.
- **No to-do comes twice:** `reminders.set` says the server's time of the list (`asOf`), the app tells the server from when on it
  has no reminder of its own, and the server pushes from then on.

| Call or event | What |
|---|---|
| `push.state` | `state`: `on`, `off`, `unasked` or `unavailable` (the server has no key for Apple's service, or the build is not signed for push) |
| `push.enable` | Asks, where the system's question was never answered, and registers. The same answer |
| `notices.keep` | `unread`: up to 100 ids. Pushed notices that are shown and not among them are taken away; those of the last minute stay, and one without an id goes only when nothing is unread |
| `notices.changed` (event) | A push has come with the app in front: the page reads its notices again |

The page never sees the device's address or a key. All four are offered in the account's place only, and there in
every build, with `nav.open`, which a tap on a notice needs. A build without `reminders.set` says no `asOf`, so the server pushes every to-do.

## Sending to another app

A link, a text or files go through the system's share sheet (`share.open`, Core's
`docs/design/apps.md` §7.11; `PetalBook/SendOut.swift`). The page says what, the app
shows the sheet, and the page never learns what was chosen.

- **Where the window shows a sheet at a place**, as a wide one of an iPad does, it
  points at what was pressed. A narrow window has it from the bottom.
- **Files are fetched by the app**, with the page's session, from the server or from
  the engine of the place. Their content does not pass through the page. At most 20
  files and 100 MB together, and all of them or none.
- **Only addresses of the place** are fetched: a file of a space, a file of a page
  shared on its own, or the export of one page. Anything else is refused.
- **What was fetched stays** after the sheet closes, as the other app may still read
  it. It goes a day later, at the next start, or at a sign-out.
- **It ends with its page:** another document, the other place or a sign-out before
  the sheet is up, and no sheet comes.
- **Not made:** `share.open.pdf`, so the page offers no PDF here, and receiving from
  other apps.

## Without a connection

Until the phone has an engine:

- The app starts, because the interface is on the device.
- A page opened before can be read, marked with the time it was last renewed. It
  cannot be edited, except for the person's own text that was not sent yet.
- Nothing is stored for an organization that forbids offline copies. What is
  stored goes with sign-out.

Core draws all of this. The app reports a failed request and a change of
network; the system's "online" is never taken as proof.

## With an engine on the phone

An engine lets the spaces kept on the phone be read and written without a
connection, and sends the changes later. How is open (Core's `apps.md` §9.4): iOS
cannot start the `git` program, so a pure-Go Git library is measured on a real
phone first. If it is not good enough, server spaces sync through the server
without Git.

## Navigation

- **Bottom bar (iPhone):** Home, Search, New (quick capture), Activity, Me.
  Calendar and to-dos open from Home, so a new feature does not change the bar.
- **Closed iPhone Duo:** the same entries in the system's own bar at the side, under the
  clock. When the web hides it, it goes at once; it fades in when it returns.
- **Back:** a button at the start of the web's top bar ([request 25](core-requests.md)),
  and the swipe from the left edge. Both go back one page within the tab, and at the
  tab's first page there is no button. A dialog or menu that is open in the page closes
  first.
- **No native top bar.** Above the web's own top bar and its editing bar it made three
  rows and showed the title twice.
- **Each tab keeps its place** when another tab is opened.
- **With the keyboard up,** the bottom bar holds still and the keyboard lies over it. It
  goes only when a low keyboard would leave a piece of it. The bar at the side gives way
  only to a keyboard that covers it.
- **One navigation only:** inside the app the web hides its own bottom bar, its sidebar
  button and its bell.
- **Loading, no connection and errors** are Core's views, never an empty web view.

## iPad

- The layout follows the width of the window, not the device: Split View, Stage
  Manager and rotation change it while the app runs.
- From 768 pt: the web's own sidebar with spaces, folders and tags, and no bar from the
  app. A page's text keeps a readable width. Narrower: the iPhone layout.
- Changing the size keeps the page, the place in it and unsaved text.
- Hardware keyboard shortcuts, the pointer, and drag and drop of files work.
- The page is told whether a keyboard is connected (`keyboard.hardware`, Core's
  `docs/design/apps.md` §7.8; `PetalBook/DeskKeyboard.swift`, by `GCKeyboard`), so that its
  bar with the tools comes at once, on an iPhone too.
- Checked at full screen, half and one third, in both orientations, on the
  smallest and the largest iPad.

## App Store review

Rules read on 2026-12-21; check them again before submitting.

| Rule | What the app needs |
|---|---|
| 4.2 Minimum functionality | More than a repackaged website: native navigation, quick capture, share sheet, notifications |
| 2.5.2 Downloaded code | Updates of the interface only correct what is there |
| 4.8 Login services | Sign in with Apple beside Google and GitHub |
| 5.1.1(v) Accounts | Deleting the account from inside the app |
| 1.2 User content | Filtering, reporting, blocking a person, and contact details |
| 3.1.1 Payments | Digital features sold in the app use in-app purchase |
| 5.1.1(i) Privacy | A privacy policy, linked in the app and in App Store Connect |
| 2.1 Review access | A demo account that works while the app is reviewed |
