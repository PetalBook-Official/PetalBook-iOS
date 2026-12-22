# Contributing

The same rules as PetalBook Core apply here, including its contributor licence
agreement (CLA): see Core's
[`CONTRIBUTING.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/CONTRIBUTING.md#contributor-licence-agreement).

Changes to the page editor or the rest of the web app go to Core; this
repository holds the native app only.

## Working rules

- **Branches** start from the newest `origin/main`, one for each task. Nothing is
  pushed to `main` directly, and pushed history is not rewritten.
- **A fault you find, you may fix**, in this repository or in another one of
  PetalBook's, if nobody is working on the same files; see
  [Fixes in other repositories](#fixes-in-other-repositories). The app never changes
  Core's web on its way in: no copy of it, and no styles or scripts put into the page.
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

## Fixes in other repositories

This holds wherever the work is done, on a Mac, an iPad or elsewhere.

1. **See whether the files are free.** Look at the open pull requests, and at the
   branches that are pushed but not merged:

   ```bash
   git fetch --prune
   for b in $(git for-each-ref --no-merged origin/main --format='%(refname:short)' refs/remotes/origin); do
     git diff --name-only "origin/main...$b" -- path/to/file | sed "s|^|$b: |"
   done
   ```

   If somebody else changes the same files, do not start: add an entry to
   [`docs/core-requests.md`](docs/core-requests.md) instead.
2. **Open a draft pull request with the first commit**, so that others see which files
   are taken.
3. **Keep it to one fault**, with a test that failed before the fix, and pass that
   repository's own checks (`make check` in Core).
4. **Leave the merging to the maintainer**, who also settles conflicts. A change that
   can be seen carries pictures, narrow and wide, light and dark.

**Ask first**, with an entry in `docs/core-requests.md`, when the change touches the API
or the contract with the apps, how data is stored, sign-in or permissions, the design,
or a dependency; and for new features.
