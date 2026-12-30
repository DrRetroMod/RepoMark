<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Art/logo-dark.svg">
    <img src="Art/logo.svg" alt="RepoMark" height="110">
  </picture>
</p>

A Mac menu bar app that keeps your GitHub repos bookmarked in Safari, in the folder you choose.

> [!WARNING]
> **This is an early alpha (0.0.1).** Adding to a real Safari library and opening at login haven't been fully
> tested yet, so try it with one or two repos first.

## Features

- Checks GitHub every hour and asks whether to bookmark new repos, or adds them without asking
- Skips repos already bookmarked anywhere in Safari
- Leaves out archived repos and forks without your own code, unless you tick them
- Names each bookmark after the project and keeps the repos in the folder in A–Z order
- Light and dark mode, and an option to open at login

## Requirements

- macOS 14 or later
- Xcode or its command line tools, to build it
- [GitHub CLI](https://cli.github.com) (`brew install gh`). You can sign in from RepoMark's setup guide.

## Build

```bash
./build.sh
```

This makes `RepoMark.app` in this folder. Open it and follow the setup guide.

If you have an Apple Development or Developer ID certificate, the script signs with it. Without one,
macOS will ask for Full Disk Access again after each rebuild.

Run the tests with `./build.sh test`. They use made-up bookmarks, never your real ones.

## Safari and Full Disk Access

macOS only lets apps read Safari's bookmarks if they have Full Disk Access. RepoMark uses it for Safari's
bookmarks and its reopen setting, and to see whether a download is running.

- Safari must be closed while bookmarks are added, or it could overwrite them. RepoMark either waits until
  you quit Safari, or offers to close and reopen it. It doesn't offer that if Safari is busy or isn't set to
  reopen your pages.
- It only adds bookmarks and sorts the repos in the folder it adds to. It never deletes any.
- Before each change it saves a backup in `~/Library/Safari/RepoMark Backups`, keeping the last 10.
- The GitHub CLI runs without RepoMark's Full Disk Access, and RepoMark never sees your GitHub password.

Bookmark syncing through iCloud hasn't been tested.

## Icon hidden?

Menu bar managers such as Ice can hide new icons. Show the hidden icons, then hold ⌘ and drag RepoMark to
the visible side. Opening RepoMark again also brings up its window.
