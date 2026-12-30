# PetalBook for iOS

[简体中文](README.zh-CN.md)

The PetalBook app for iPhone and iPad.

**Status: the web interface inside the app, with native navigation, see
[`docs/shell-navigation.md`](docs/shell-navigation.md). Sample data only.**

## What this repository holds

A thin native shell around PetalBook's own web interface, which comes from
[PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core) and is
packed into the app. Only data comes from the server.

- **Native:** the bottom bar of a narrow window, back, notifications, the share
  sheet and quick capture.
- **Web:** everything else: sign-in, pages and the editor, page lists, search,
  calendar, settings. A new feature is written once, for the web, and every
  platform has it. A screen becomes native later only if it is not good enough
  on a phone.

The design is in Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md):
§7 is the contract between an app and the web content, §8 is sign-in, §9.4 is
what is decided and what is open for phones.

How the shell behaves, the iPad layout and what review asks for:
[`docs/shell.md`](docs/shell.md). The build for testers:
[`docs/test-build.md`](docs/test-build.md). Releases: [`docs/release.md`](docs/release.md). Sign in with Apple:
[`docs/apple-sign-in.md`](docs/apple-sign-in.md).

## Building

`scripts/web.sh <path to Core>` puts the web interface in, and `scripts/engine.sh` the engine
([`docs/engine.md`](docs/engine.md)); both once before the app is built.

## What comes next

The next work, in order: [`docs/plan.md`](docs/plan.md).

## Licence

AGPL-3.0, like Core (see `LICENSE`). Contributions are on Core's terms; see
`CONTRIBUTING.md`.
