<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Art/logo-dark.svg">
    <img src="Art/logo.svg" alt="RepoMark" height="110">
  </picture>
</p>

A Mac menu bar app that keeps your GitHub repos bookmarked in Safari, in the folder you choose.

> [!WARNING]
> **This is an early alpha (0.0.2).** Adding to a real Safari library and opening at login haven't been fully
> tested yet, so try it with one or two repos first.

## Features

- Checks GitHub every hour and asks whether to bookmark new repos, or adds them without asking
- Skips repos already bookmarked anywhere in Safari
- Leaves out archived repos and forks without your own code, unless you tick them
- Names each bookmark after the project and keeps the repos in the folder in A–Z order
- Light and dark mode, and an option to open at login

## Install

You need macOS 14 or later, on an Apple silicon or Intel Mac, and the [GitHub CLI](https://cli.github.com)
(`brew install gh`). You can sign in to GitHub from RepoMark's setup guide.

1. Download `RepoMark.zip` from [Releases](https://github.com/DrRetroMod/RepoMark/releases), unzip it and move
   RepoMark to Applications.
2. Open it. It isn't signed by a registered Apple developer, so macOS blocks it the first time. Go to
   **System Settings > Privacy & Security**, scroll down and choose **Open Anyway**.
3. Follow the setup guide.

## Updates

RepoMark checks its releases every hour, installs a newer version and restarts by itself. Turn off **Update
RepoMark automatically** to stop that, or choose **Check for Updates** in the menu. It must be in a folder you can
write to, such as Applications. A download is only opened if it's signed with the project's key, and only installed
if the app inside is signed with RepoMark's own certificate. That should also let macOS keep Full Disk Access.

Version 0.0.1 can't update itself. Install 0.0.2 by hand, then turn Full Disk Access off and on again once.

## Build

With Xcode or its command line tools:

```bash
./build.sh
```

This makes `RepoMark.app` in this folder, signed with your own Apple certificate if you have one, so macOS
remembers Full Disk Access between builds.

`./build.sh release` makes the zip to share and its signature. It needs RepoMark's certificate and update key, which
aren't in this repo. For a fork, make your own with `Tools/make-signing.sh` and `swift Tools/sign-update.swift
--public`, then change the key and certificate in `Sources/Update.swift`.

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
