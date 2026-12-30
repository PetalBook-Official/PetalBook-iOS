# Making a release

[简体中文](release.zh-CN.md)

A tag makes a draft. Publishing the draft sends the app to Apple. Nothing else does.

| Tag | Mark on GitHub | Where it goes |
|---|---|---|
| `v1.2.3-rc.1` | Pre-release | The internal testers of TestFlight |
| `v1.2.3` | Release | Apple's review. It goes on sale by itself once approved |

This is the app for the official server. For a build that asks a test server: [test-build.md](test-build.md).

## The steps

1. Merge to `main` what the release is to hold, and wait until CI is green there.
2. Tag that commit and push the tag: `git tag v1.2.3-rc.1 && git push origin v1.2.3-rc.1`.
3. Wait for the workflow "Release". It archives the app without any key, and makes a draft release with the archive.
4. Open the draft. For an update in the App Store, replace each `WRITE HERE` with what is new, one heading for each language
   of the app's page there (`## en-US`, `## zh-Hans`). The first version of the app needs none.
5. Press **Publish**. The same archive is signed, checked and uploaded, and goes where the table says.

If a step fails, the log says why. Put it right, and choose **Re-run failed jobs**: each step first looks at what Apple has, so
nothing is uploaded or handed in twice. Editing the text of the release is enough for a new run to read it. A run can be repeated
for 30 days; after that, make a new tag. Publish one release after another: of several that wait for their turn, GitHub keeps only the
last, and the others have to be run again.

## Versions

- The version is the tag without `-rc.N`. Nothing is changed in the project for it.
- The build number is the minute the run began, in UTC, and the number of the run: `202612310405.7`. It rises by itself, also
  above the builds of `scripts/test-build.sh`, and a run that is repeated keeps its own.
- Once `1.2.3` is on sale, Apple takes no further build of it, a candidate neither: go on with `1.2.4`.

## What stops a release

`scripts/release-check.sh` looks before the build, after it and after signing. A release stops when

- it is not on `main`, or its tag and its mark on GitHub do not go together;
- it is a development or test build, takes settings of one machine, or asks another server than `https://web.petalbook.app`.
  That address is in the script too, on purpose: whoever changes the server changes both;
- the interface is not from the Core that `engine/go.mod` names, or lacks the official server's defaults;
- the archive was not made by this workflow from this tag (GitHub's attestation);
- the signature lacks Sign in with Apple or the server's address;
- another version is with Apple already, or a refused one is still open there;
- a secret is missing. The log names it.

**The Core named today (`4dae2b3a`) is older than `cda91c67`**, the first with the official defaults
(`VITE_PETALBOOK_OFFICIAL=1`). A release made now works, but its first sign-in page has no ways to sign in until the server has
answered; the log warns of it. To take a newer Core: [engine.md](engine.md#building).

## Setting it up, once

Only the owner can do this. Nothing of it goes into the repository.

1. **GitHub**, Settings → Environments: make `release`. Under "Deployment branches and tags" choose "Selected branches and tags",
   and add the **tag** rule `v*`. Do this before the first release is published: GitHub makes an environment that is missing by
   itself, and that one admits everything. A rule for tags (Settings → Rules) that lets only the owner make `v*` is a good second lock.
2. **App Store Connect**, Users and Access → Integrations → App Store Connect API: a team key with the role **App Manager**.
3. **The developer account**: the identifier `app.petalbook.ios` with Sign in with Apple and Associated Domains; a certificate of
   the kind Apple Distribution, exported from Keychain Access as a `.p12` with a password; and a profile of the kind
   App Store Connect for the two.
4. **App Store Connect**, the app: a group for internal testing in TestFlight; and for the first release, its page (description,
   pictures, privacy, age, price, contact for review).
5. Put these secrets **into the environment** `release`, not into the repository's own secrets:

| Secret | What |
|---|---|
| `ASC_KEY` | The text of the key's `.p8` file |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | Beside the key in App Store Connect |
| `DISTRIBUTION_CERTIFICATE` | The `.p12` in base64: `base64 -i file.p12 \| pbcopy` |
| `DISTRIBUTION_CERTIFICATE_PASSWORD` | Its password |
| `PROVISIONING_PROFILE` | The profile in base64 |

The certificate and the profile end after about a year. Then make both again, and replace the three secrets. An app that is on sale
is not touched by that.

## Why a certificate, and not Apple's cloud signing

Apple's pages were read on 2026-12-31.

| | Certificate and profile (chosen) | Cloud signing |
|---|---|---|
| Key | App Manager | Admin |
| What the owner makes | Key, certificate, profile | Key only |
| Each year | Certificate and profile again | Nothing |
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
sh scripts/release.test.sh       # version, build number, the checks, the profile
node --test tools/release/*.test.mjs       # App Store Connect, with a stand-in for Apple's server
```

CI runs both. An archive can be made on any Mac, once `scripts/engine.sh` and `scripts/web.sh` have run:
`scripts/release-archive.sh 1.2.3 1`.

## Not tested

Everything that needs a key or a tag: the workflow "Release" itself, signing, the upload, what Apple's servers answer, TestFlight
and review. That the export keeps Sign in with Apple and the server's address is known from other projects only; the check after
signing stops a release where they are missing, before anything is uploaded.
