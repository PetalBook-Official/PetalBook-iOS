# PetalBook for iOS

[简体中文](README.zh-CN.md)

The PetalBook app for iPhone and iPad.

**Status: no code yet.**

## What this repository holds

The native app only. The page editor is PetalBook's own web editor, shown in a
web view; it comes from
[PetalBook Core](https://github.com/PetalBook-Official/PetalBook-Core).

The design is in Core's
[`docs/design/apps.md`](https://github.com/PetalBook-Official/PetalBook-Core/blob/main/docs/design/apps.md):
§7 is the contract between an app and the web content, §8 is sign-in, §9.4 is
what is decided and what is open for phones.

## What can start now

- The native frame around a page: navigation, page lists, search, settings and
  the app lock, with made-up data.
- The web editor in a web view: the keyboard, the bar above it, selection.
- A measurement on a real iPhone: a Git library written in Go alone, with a
  space of real size (commit, history, sync; time and memory). The result
  decides how local spaces work on a phone.

Signing in and real data wait for the server's sign-in for apps; the contract
for it will be linked here.

## Licence

AGPL-3.0, like Core (see `LICENSE`). Contributions are on Core's terms; see
`CONTRIBUTING.md`.
