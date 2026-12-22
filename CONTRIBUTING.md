# Contributing

The same rules as PetalBook Core apply here, including its contributor licence
agreement (CLA): see Core's
[`CONTRIBUTING.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/CONTRIBUTING.md#contributor-licence-agreement).

Changes to the page editor or the rest of the web app go to Core; this
repository holds the native app only.

## Working rules

- **Branches** start from the newest `origin/main`, one for each task. Nothing is
  pushed to `main` directly, and pushed history is not rewritten.
- **Core's web is not changed from here**, neither by a copy nor by styles or
  scripts put into the page. What the app needs from it is an entry in
  [`docs/core-requests.md`](docs/core-requests.md): what, why, and the shape hoped
  for.
- **The design is settled in** [`docs/shell.md`](docs/shell.md) **and**
  [`docs/plan.md`](docs/plan.md). If your work shows that one of them is wrong,
  say so in your task's own document instead of changing them beside the code.
- **This repository is public.** No private addresses, names of computers, e-mail
  addresses, local paths, team identifiers, certificates or keys, and none in
  screenshots and recordings. Signing settings stay in `Config/Local.xcconfig`,
  which git ignores. Test with Core's sample data, never with a real account.
- **What was not tried is "not tested"**, not "should work". A result names the
  device and the iOS version.
- **No upload and no signing change without the owner:** nothing goes to App Store
  Connect or TestFlight, and no certificate, identifier or setting of the
  developer account is made or changed, before the owner has agreed.
- **Documents** are in English (`X.md`), and in Chinese (`X.zh-CN.md`) where that
  file exists. Change both together.
