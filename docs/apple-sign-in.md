# Sign in with Apple in the app

[简体中文](apple-sign-in.zh-CN.md)

**Written without a Mac: neither compiled nor run.** What to check is [at the end](#to-check-on-a-mac-and-a-device).

The page draws the button, in Apple's colors and beside the other providers. The app then
shows Apple's own sheet instead of Apple's web page. The contract is in Core's `docs/api.md`
(`POST /api/app/signin/apple`) and `docs/design/apps.md` §7.2.

## The sheet

1. The page asks for `signin.external` or `account.reauthenticate` with `native: "apple"`,
   which it copies from the provider. Without it, or with another word, the web sheet opens as
   before. An organization's single sign-on always uses the web sheet.
2. The app begins the sign-in at the server, and opens the sheet with a `nonce` made from
   that sign-in's secret. The server makes the same one, so an answer fits one sign-in only.
3. The identity token, the code and, the first time, the name go from the app to the server.
   The page gets the result alone.
4. Apple gives the name with the first permission alone. If the server did not take that answer
   (no connection, or Apple could not be reached), the name stays in the keychain, by Apple's
   identifier of the person, and goes with their next one. It is forgotten once the server took
   it, and at a sign-out.

| The sheet ends with | What follows |
|---|---|
| An answer | The server's word. A refusal is reported and not tried again in the web sheet |
| Closed by the person | `canceled` |
| 10 minutes | `failed`, `expired` |
| Any other error | The web sheet, in the same sign-in. So it is without an Apple Account on the device, and in a build without the entitlement |

## When Apple says that it is over

A person can stop using Apple with PetalBook in the settings of their Apple Account.
[TN3194](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)
then wants the app to go back to being signed out, and its data on the device deleted.

- **For a sign-in made in Apple's sheet** the app keeps Apple's identifier of the person in
  the keychain, with the sign-in, until that ends. After a sign-in through the web sheet it has none,
  and only the server hears of it.
- **It asks for the state** at the system's notice (`credentialRevokedNotification`) and each
  time the app comes to the front, as there is no notice while it does not run. Only `revoked` counts, not "not
  found" or an error. While a sign-in is open, it waits.
- **Then it asks our server** whether Apple still signs this account in:

| Server | The app |
|---|---|
| Has ended the device's sign-in | Signs out and clears |
| The Apple Account of this sign-in is still linked | The same |
| It is no longer linked, and the device's sign-in is good | Stays signed in, also when another Apple Account is linked now. The person removed it in PetalBook itself, and the server told Apple |
| Does not answer | Nothing; it asks again the next time |

- **Which link it is** the app asks once after such a sign-in (`GET /api/account/links`), and keeps
  its `id`. While the server has not said it, any link to Apple counts.
- **What a newer version of the app made on this device is deleted by no sign-out** ([engine.md](engine.md)), this one
  neither: it is refused. Where the device's sign-in is still good the person stays signed in, and it is tried again the next
  time. After an update it goes through as usual, which with changes that are not sent means once they are.
- **Signing out** here is the usual one: tokens, cookies, stored pages and files go. Text
  that no server has yet stays, as it exists nowhere else.

This is an exception to "Only the server ends a sign-in" in [shell.md](shell.md#sign-in), which
should be adjusted when this is accepted.

## Signing

- `Config/PetalBook.entitlements` has `com.apple.developer.applesignin`, for the app and not for its tests.
- It also has `com.apple.developer.associated-domains` with `webcredentials:$(SERVER_HOST)`: the web
  sheet returns to an `https` address, and Apple asks for this then ([request 7](core-requests.md)).
  `SERVER_HOST` is the host of `build/server.json`, set in `Config/Base.xcconfig`; for the test build
  `scripts/test-build.sh` takes it from the address. A build whose server has another host stops
  (`scripts/server-origin.sh`).
- **The other half is the server's:** `/.well-known/apple-app-site-association` lists
  `TEAMID.app.petalbook.ios` under `webcredentials` once `serve` has `--apple-app-id`. Apple fetches the file from
  its own servers, by the host **without a port** and over `https`: a server that only answers at
  another port, or that is not reachable from outside, is probably not found.
- The identifier needs both capabilities, Sign in with Apple and Associated Domains. With automatic signing, Xcode may turn them on.
- A team outside the Apple Developer Program can sign for neither: `APP_ENTITLEMENTS =` in
  `Config/Local.xcconfig` leaves both out. Apple's own sheet then does not open, and on a device the
  web sheet probably does not either.

## For the App Store

- **4.8:** Apple stands beside the other providers and can hide the address.
- **Privacy manifest and the answers in App Store Connect:** the app now hands the name and
  address from Apple's sheet to the server. `PrivacyInfo.xcprivacy` declares name, email address, user ID,
  device ID (new with [pushed notices](shell.md#pushed-notices): the address Apple gives the app on the device), photos or videos,
  and other user content: each linked to the person, for the app's function, never for
  tracking. **The owner confirms the list**, which must match the answers in App Store Connect and the
  privacy policy. Still to be decided there: whether the sound of files and videos (audio data), the
  device's name, crash reports that a person sends, and the places the server finds for IP
  addresses (coarse location) are to be declared too.
- **One identifier for the test build and the store's** ([test-build.md](test-build.md)): Apple knows one
  app. If the test server and the official one both have Sign in with Apple, removing Apple or
  deleting an account on one probably ends the person's permission for both, and Apple's notice goes
  to the one address that the identifier has. Whoever tests this uses an Apple Account that is
  not used on the other server.

## To check on a Mac and a device

- That it compiles, and the tests in `SignInTests.swift` ("Apple's own sheet").
- On a device with an Apple Account: signing in, the name at the first time only, hiding the address,
  canceling, linking, proving again, and that the same account opens as through the web.
- On a device without one: what the system shows, and that the web sheet follows.
- A build signed without the entitlements.
- That the web sheet opens on a device and comes back, for Google, Microsoft and GitHub too, and that the signed app
  names the server's host: `codesign -d --entitlements - PetalBook.app`.
- An answer the server did not get (airplane mode after Apple's sheet): the name is there with the next one.
- Another Apple Account linked in place of the first: the device stays signed in.
- Stopping the use of Apple in Settings, with the app open, in the background and ended; and
  removing Apple in PetalBook, after which the person stays signed in.
- What the simulator says of the state after a sign-in. If it says `revoked`, the app signs out there.
- iPhone SE, also with large text: the Apple button is seen without scrolling.
