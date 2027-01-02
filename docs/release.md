# Making a release

[简体中文](release.zh-CN.md)

A tag makes a draft. Publishing the draft sends the app to Apple. The first upload is made by hand instead, in Xcode:
[below](#the-first-upload-by-hand).

| Tag | Mark on GitHub | Server | Where it goes |
|---|---|---|---|
| `v1.2.3-rc.1` | Pre-release | The test server, which the environment `release` names. Configuration `TestFlight` | The internal testers of TestFlight |
| `v1.2.3` | Release | The official one, and no other | Apple's review. It goes on sale by itself once approved |

**The address of the test server stays out of this repository**, its logs and its releases. Whoever has the app can read it out of
it, and the files of a release are public. So a prerelease has only the interface and the engine attached. The app is made, checked, signed and
uploaded in one job when the draft is published, and that job leaves no file behind.

**The app for TestFlight** is like the one for the store, but for two things: its server, and that it keeps spaces on the device
(`ENGINE_WRITES`; the interface is told so by the same setting). It nowhere says "test". The configuration `Test` does, on the Home
Screen and in Settings under "About", and is for testing outside TestFlight; on a device, one takes the place of the other: [test-build.md](test-build.md).

## The steps

1. Merge to `main` what the release is to hold, and wait until CI is green there. It runs every test; the release runs none again, and stops without it.
2. Tag that commit and push the tag: `git tag v1.2.3-rc.1 && git push origin v1.2.3-rc.1`.
3. Wait for the workflow "Release". It uses no key. For a release it archives the app and attaches
   the archive to a draft. For a prerelease it attaches the parts, and only tries the archive, with an invented address.
4. Open the draft. For an update in the App Store, replace each `WRITE HERE` with what is new, one heading for each language
   of the app's page there (`## en-US`, `## zh-Hans`). The first version of the app needs none.
5. Press **Publish**. A release is that same archive; a prerelease is archived now, for the test server. It is signed, checked and
   uploaded, and goes where the table says. A prerelease is marked for internal testing only, so it can never go on sale.

If a step fails, the log says why. Put it right, and choose **Re-run failed jobs**: each step first looks at what Apple has, so
nothing is uploaded or handed in twice. Editing the text of the release is enough for a new run to read it. A run can be repeated
for 30 days; after that, make a new tag. Publish one release after another: of several that wait for their turn, GitHub keeps only the
last, and the others have to be run again.

## The first upload, by hand

CI is not needed for it, and testing does not wait for CI. The owner is at the Mac. Needed before: the
[app's record and the group for testers](#setting-it-up-once), the owner's account in Xcode (Settings → Accounts), and the team in
`Config/Local.xcconfig`.

```bash
(cd ../PetalBook-Core/web && npm ci)
VITE_PETALBOOK_OFFICIAL=1 scripts/web.sh ../PetalBook-Core      # Core at the commit scripts/core-pin.sh prints
scripts/engine.sh
scripts/test-build.sh --testflight https://test.example.com:8443 0.1.0
TEST_SERVER=https://test.example.com:8443 python3 scripts/check-archive.py testflight build/PetalBook-TestFlight-0.1.0-….xcarchive
open build/PetalBook-TestFlight-0.1.0-….xcarchive
```

In Xcode's Organizer: **Distribute App**, then **TestFlight Internal Only**. Such a build can never go on sale, which is right for one
that asks a test server. Let Xcode manage the signing: Apple then keeps the certificate, and nothing has to be exported. After some
minutes the build is in TestFlight; give it to the group there, unless the group takes every build.

Later uploads can be made in the same way, or by a tag. A tag fixes its build number when it is pushed: publish its draft before
you make the next build by hand, else its number is the lower one.

## Apple's question about encryption

No build says whether it uses encryption: `ITSAppUsesNonExemptEncryption` is in neither the app nor the extension, and
`scripts/check-archive.py` stops if it is. So after every upload the build waits in TestFlight as "Missing Compliance", and nobody
can test it before the owner has answered there (**Manage**). The answers since 2026-12-31:

1. The kind of encryption: the second, "Standard encryption algorithms instead of, or in addition to, using or accessing the
   encryption within Apple's operating system". The engine brings Go's own TLS and an SSH library.
2. Available in France: **No**. As long as this is the answer, the app is not to be offered in France.

A release for the store is handed in right after its upload. It has never run; most likely Apple refuses while the question is open.
Then answer, and choose **Re-run failed jobs**.

It is a statement to Apple, and the owner's alone. If Apple gives a code for it, the owner decides whether the project gets it.

## Versions

- The version is the tag without `-rc.N`. Nothing is changed in the project for it.
- The build number is the minute the run began, in UTC, and the number of the run: `202612310405.7`. It rises by itself, also
  above the builds of `scripts/test-build.sh`, and a run that is repeated keeps its own.
- Once `1.2.3` is on sale, Apple takes no further build of it, a candidate neither: go on with `1.2.4`.

## What stops a release

`scripts/release-check.sh` looks at what the app is made from, and `scripts/check-archive.py` at the app, before and after signing.
A release stops when

- it is not on `main`, or its tag and its mark on GitHub do not go together;
- it is a development or test build, takes settings of one machine, or asks another server than `https://web.petalbook.app`.
  That address is in the scripts too, on purpose: whoever changes the server changes `build/server.json`, `Config/Base.xcconfig` and
  `scripts/check-archive.py`;
- a prerelease has no address of a test server (secret `TEST_SERVER`), or does not ask that one alone;
- it keeps spaces on the device and is for the store, or does not and is for TestFlight; or it asks for an App Group, which this
  version is not to have. Both are set at the head of `scripts/check-archive.py`, so that they change on purpose;
- it does not hold exactly one extension, the one for notices (`app.petalbook.ios.push`), with the app's version and build number,
  made for devices; or the extension holds the engine, the interface or a server's address;
- the keychain groups are not as they have to be: the app has its own first (`<prefix>.app.petalbook.ios`, which holds the
  sign-in) and then the one for notices (`<prefix>.app.petalbook.push`); the extension has the one for notices alone;
  `PBPushGroup` in both `Info.plist` files is that one;
- `aps-environment` is not `production` (a signature for development may say `development`), or the background mode
  `remote-notification` is missing;
- the version, the icon, the texts for permissions, the privacy manifest, the background modes or what the app asks of the system
  differ from what this repository says;
- the interface is not from the Core that `engine/go.mod` names, or lacks the official server's defaults;
- the attached file was not made by this workflow from this tag (GitHub's attestation);
- the signature lacks Sign in with Apple or the server's address;
- one of the two profiles is missing, ended, of another kind, team or App ID, or the app's lacks a right;
- another version is with Apple already, or a refused one is still open there;
- a secret is missing. The log names it.

Both kinds have the official server's defaults (`VITE_PETALBOOK_OFFICIAL=1`): the ways to sign in, the links and the addresses that
the first page shows until the server has answered. From then on the server's own answer counts, also with a test server.

## Setting it up, once

Only the owner can do this. Nothing of it goes into the repository. The first upload by hand needs the app's identifier, its record
and the group for testers (in 3 and 4). All the rest is for CI alone.

1. **GitHub**, Settings → Environments: make `release`. Under "Deployment branches and tags" choose "Selected branches and tags",
   and add the **tag** rule `v*`. Do this before the first release is published: GitHub makes an environment that is missing by
   itself, and that one admits everything. A rule for tags (Settings → Rules) that lets only the owner make `v*` is a good second lock.
2. **App Store Connect**, Users and Access → Integrations → App Store Connect API: a team key with the role **App Manager**.
3. **The developer account**: two identifiers, `app.petalbook.ios` with Sign in with Apple, Associated Domains and Push
   Notifications, and `app.petalbook.ios.push` for the extension, which needs nothing switched on; a certificate of the kind Apple
   Distribution, exported from Keychain Access as a `.p12` with a password; and two profiles of the kind App Store Connect with
   that certificate, one for each identifier. **A profile of the app that was made before Push Notifications was switched on has to
   be made again**, and its secret replaced. The key with which the server sends notices is set up on the server, not here.
4. **App Store Connect**, the app: its record with the identifier `app.petalbook.ios`; a group for internal testing in TestFlight; and for the first release, its page (description,
   pictures, privacy, age, price, contact for review).
5. Put these secrets **into the environment** `release`, not into the repository's own secrets:

| Secret | What |
|---|---|
| `ASC_KEY` | The text of the key's `.p8` file |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | Beside the key in App Store Connect |
| `DISTRIBUTION_CERTIFICATE` | The `.p12` in base64: `base64 -i file.p12 \| pbcopy` |
| `DISTRIBUTION_CERTIFICATE_PASSWORD` | Its password |
| `PROVISIONING_PROFILE` | The app's profile (`app.petalbook.ios`) in base64 |
| `PROVISIONING_PROFILE_NOTICES` | The extension's profile (`app.petalbook.ios.push`) in base64 |
| `TEST_SERVER` | The address of the test server, for prereleases: `https`, small letters, with its port and without a path. A secret, not a variable: variables are shown |

The certificate and the profiles end after about a year. Then make all three again, and replace the four secrets of them. An app that is on
sale is not touched by that.

## Why a certificate, and not Apple's cloud signing

Apple's pages were read on 2026-12-31.

| | Certificate and profile (chosen) | Cloud signing |
|---|---|---|
| Key | App Manager | Admin |
| What the owner makes | Key, certificate, two profiles | Key only |
| Each year | Certificate and profiles again | Nothing |
| If the secrets leak | Somebody can upload and hand in versions, and sign as us until the certificate is revoked | The same, and also manage people, certificates and the whole account |

`xcodebuild -exportArchive` can sign with a certificate that Apple keeps, using an App Store Connect key
(`-allowProvisioningUpdates`, `-authenticationKeyPath`). But
[Apple's table of roles](https://developer.apple.com/help/account/access/roles/) gives that certificate to the Account Holder and
to Admins; others need an extra permission, which is described for people. A
[key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) has roles only, and Apple says nowhere
that it can have that permission. Reports from other projects differ. An Admin key is too much to keep for the sake of one file a year.

An individual key is no way out: by Apple's documents it cannot reach certificates and profiles.

**No fastlane:** `xcodebuild`, `altool` and Apple's API do all of it, and a small script (`tools/release/store.mjs`) without
dependencies calls the API. Fewer foreign programs see the key.

## Checks

```bash
sh scripts/release.test.sh       # version, build number, the checks, the profiles, the hidden address
node --test tools/release/*.test.mjs       # App Store Connect, with a stand-in for Apple's server
```

CI runs both. An archive can be made on any Mac, once `scripts/engine.sh` and `scripts/web.sh` have run:
`scripts/release-archive.sh release 1.2.3 1`, or `TEST_SERVER=… scripts/release-archive.sh testflight 1.2.3 1`.

That archive is made without a team, and is signed in nobody's name by `scripts/release-adhoc.sh`, the extension first. Signing
for the store (`scripts/release-sign.sh`) does it once more with the team's prefix from the profile, which the keychain groups and
`PBPushGroup` need, and then exports.

`scripts/check-archive.py` takes any archive or app, and says all that is wrong with it. It does not print the address:

```bash
python3 scripts/check-archive.py release build/PetalBook.xcarchive
TEST_SERVER=… python3 scripts/check-archive.py testflight PetalBook.app
```

## Not tested

The upload by hand, and everything that needs a key or a tag: the workflow "Release" itself, signing, the upload, what Apple's servers answer, TestFlight
and review. That the export keeps Sign in with Apple and the server's address is known from other projects only. That it takes the
two profiles and keeps push and the keychain groups with their prefix has not been tried either. The check after signing stops a
release where any of this is missing, before anything is uploaded.

## What only a real device shows

Check these with a build from TestFlight before a release with pushed notices:

- That the extension is started at all: a notice arrives with who and what, not only the sentence. `simctl push` does not start it.
- A notice with a title and an empty body: what iOS shows for it.
- A push after a restart and before the first unlock: the keys cannot be read yet, so the sentence has to stand.
- The locked screen, with previews hidden: the sentence of the group, and nothing of who or what.
- TestFlight against Apple's production service: that notices arrive, also the silent one that takes away what was read elsewhere.
