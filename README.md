# PetalBook for iOS

[简体中文](README.zh-CN.md)

The PetalBook app for iPhone and iPad.

**Status: testing the web editor in a web view, see [`docs/m0-editor.md`](docs/m0-editor.md).**

## What this repository holds

A thin native shell around PetalBook's own web app, which comes from
[PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core).

- **Native:** the bottom navigation, sign-in, notifications, the share sheet,
  quick capture and the app lock.
- **Web:** everything else: pages and the editor, page lists, search, calendar,
  settings. A new feature is written once, for the web, and every platform has
  it. A screen becomes native later only if it is not good enough on a phone.

The design is in Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md):
§7 is the contract between an app and the web content, §8 is sign-in, §9.4 is
what is decided and what is open for phones.

How the shell behaves, the iPad layout and what review asks for:
[`docs/shell.md`](docs/shell.md).

## What can start now

- First, the web editor in a web view on a real iPhone: the keyboard, the bar
  above it, selection and scrolling. This is the largest risk.
- The native shell: navigation, quick capture and the app lock, with made-up
  data.
- A measurement on a real iPhone: a Git library written in Go alone, with a
  space of real size (commit, history, sync; time and memory). The result
  decides how local spaces work on a phone.

Signing in and real data wait for the server's sign-in for apps; the contract
for it will be linked here.

## Licence

AGPL-3.0, like Core (see `LICENSE`). Contributions are on Core's terms; see
`CONTRIBUTING.md`.
