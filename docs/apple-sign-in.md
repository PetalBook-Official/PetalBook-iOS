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
| Apple is still linked | The same |
| Apple is no longer linked, and the device's sign-in is good | Stays signed in. The person removed Apple in PetalBook itself, and the server told Apple |
| Does not answer | Nothing; it asks again the next time |

- **Signing out** here is the usual one: tokens, cookies, stored pages and files go. Text
  that no server has yet stays, as it exists nowhere else.

This is an exception to "Only the server ends a sign-in" in [shell.md](shell.md#sign-in), which
should be adjusted when this is accepted.

## Signing

- `Config/PetalBook.entitlements` has `com.apple.developer.applesignin`, for the app and not for its tests.
  With automatic signing, Xcode turns the capability on for the identifier if it is off.
- A team outside the Apple Developer Program cannot sign for it: `APP_ENTITLEMENTS =` in
  `Config/Local.xcconfig` leaves it out, and the web sheet is used.
- **Missing: `com.apple.developer.associated-domains`.** The web sheet returns to an `https`
  address, for which Apple asks for `webcredentials:<host of the server>`
  ([request 7](core-requests.md)). No build has it, so on a device the web sheet probably does not
  open, for Google and the others too. The host differs between the builds, so this needs a change of its own.

## For the App Store

- **4.8:** Apple stands beside the other providers and can hide the address.
- **Privacy manifest and the answers in App Store Connect:** the app now hands the name and
  address from Apple's sheet to the server. `NSPrivacyCollectedDataTypes` is still empty. It is a
  statement to Apple about the whole app, so it is to be settled with the privacy policy.

## To check on a Mac and a device

- That it compiles, and the tests in `SignInTests.swift` ("Apple's own sheet").
- On a device with an Apple Account: signing in, the name at the first time only, hiding the address,
  canceling, linking, proving again, and that the same account opens as through the web.
- On a device without one: what the system shows, and that the web sheet follows.
- A build signed without the entitlement.
- Stopping the use of Apple in Settings, with the app open, in the background and ended; and
  removing Apple in PetalBook, after which the person stays signed in.
- What the simulator says of the state after a sign-in. If it says `revoked`, the app signs out there.
- iPhone SE, also with large text: the Apple button is seen without scrolling.
