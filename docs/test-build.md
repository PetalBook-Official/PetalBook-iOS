# The build for testers

[简体中文](test-build.zh-CN.md)

A build for testing outside TestFlight: a Release build, except that it asks a test
server and says "test". It is not the app for the App Store. The one for TestFlight is made with
`--testflight` before the address: see [release.md](release.md).

| | Release | Test |
|---|---|---|
| Server | The official one, from `build/server.json`; another address stops the build | The one passed in with the build; without one the build stops |
| Name on the Home Screen | PetalBook | PetalBook Test |
| `channel` in `shell.info` | `release` | `test` |
| Updates of the interface | Off | Off |
| Bundle identifier | `app.petalbook.ios`, its extension for notices `app.petalbook.ios.push` | The same |
| Apple's service for pushed notices | Production | Development (production for TestFlight) |

In both, nothing at run time can point the app at another server.
`scripts/server-origin.test.sh` checks which configuration takes which address.

The host of the server is also in the app's signature, so that the web sheet can come back to it. `scripts/test-build.sh`
passes it in as `SERVER_HOST`, and a build with another one stops.

## Make one

```bash
scripts/web.sh ../PetalBook-Core
scripts/test-build.sh https://test.example.com:8443
```

- A test build is made as above, without `VITE_PETALBOOK_OFFICIAL`. One for TestFlight or the App Store has it set for the web:
  `VITE_PETALBOOK_OFFICIAL=1 scripts/web.sh ../PetalBook-Core`. The interface then holds the official server's defaults
  (Core's `docs/design/apps.md`, "Before the first answer"; a Core before `cda91c67` ignores it). `vendor-web/` keeps what the last run built, so run
  `scripts/web.sh` again before the other kind of build.
- The address is `https`, with its port and without a path. It is written nowhere in this
  repository, but whoever has the app can read it out of it.
- After the address may follow the version and the build number: `… 0.1.0 7`. Without them
  the version is the project's, and the build number is the minute in UTC, so each one is
  higher than the one before.
- The archive lies in `build/`, which git ignores.
- Without `DEVELOPMENT_TEAM` in `Config/Local.xcconfig` the script stops at signing, with an
  unsigned archive, and ends with 3. It never uploads.

## What the upload asks for

Apple's pages were read on 2026-12-24.

| Item | State |
|---|---|
| Icon | There, in the archive too |
| Privacy manifest | There, with the data the app collects, which the owner confirms ([apple-sign-in.md](apple-sign-in.md#for-the-app-store)). It names the use of `UserDefaults` (reason `CA92.1`, the app's own settings): App Store Connect [does not accept](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) an app that leaves this out |
| Encryption | The build says nothing of it (no `ITSAppUsesNonExemptEncryption`), so App Store Connect asks after each upload, and **the owner answers** ([how](release.md#apples-question-about-encryption)): it is a statement to Apple ([rules](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations)) |
| Camera | There |
| Microphone | Added: "Take Video" in a file field needs it |
| Notifications | Reminders on the device, and notices that the server pushes. iOS needs no text for its question. The app has the push entitlement, and an extension with an identifier of its own |
| Location, contacts | Not used |
| Photo library | Choosing a picture needs no text. Whether iOS offers to save a picture of a page to Photos, which would need one, is open |
| Privacy policy, answers on data collected, review | Not looked into: for outside testers and the App Store |

## What the owner does

1. In the developer account: the identifier `app.petalbook.ios` with Push Notifications, the identifier `app.petalbook.ios.push`
   for the extension ([release.md](release.md#setting-it-up-once)), and the app in App Store
   Connect. It is decided that the test build has this identifier too and gets none of its
   own (2026-12-25), so there is one app, and a later app from the App Store takes the place of the test build. Each server has a store of its own
   on the device: the app then begins signed out, and finds nothing of the test server. The
   sign-in and the drafts of the test server stay on the device, and are there again when a
   test build is installed over the app. Deleting the app deletes them. To Apple's sign-in both are one app too, with an
   effect on both servers: see [apple-sign-in.md](apple-sign-in.md#for-the-app-store).
2. On the Mac that signs: sign in to Xcode, and put the team into `Config/Local.xcconfig`.
3. Run `scripts/test-build.sh --testflight` with the address of the test server, open the archive in
   Xcode's Organizer, and upload it for internal testing ([each step](release.md#the-first-upload-by-hand)).
4. In TestFlight: a group for internal testing with the testers, who are users of App Store
   Connect. A build works for 90 days.

## What Core still has to add

Settings has no "About", and the web does not call `shell.info`, so inside the app nothing
tells a test build; only the name on the Home Screen does. Wanted in Core: an "About" in
Settings with the version, and with "Test build" where `channel` is `test`. `shell.info`
gives `app` (`0.1.0`), `channel` (`development`, `test` or `release`) and, new, `build`
(`202612240130`), which the contract in Core's `docs/design/apps.md` §7.2 does not have yet.

## Not tested

Signing and the upload; the app on a device; a video with sound from the camera;
saving a picture of a page to Photos; whether
Apple takes the archive.

Whether WebKit's tracking prevention removes the sign-in after some weeks: the cookies are
in the web's store, and the server's own address is never opened as a page. Nothing points
to it so far. Watch for testers who are signed out without having done so.
