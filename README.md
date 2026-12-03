# SvnDock

[简体中文](README.zh-CN.md)

SvnDock is a native macOS Subversion client for developers who manage multiple working copies. The interface is in Simplified Chinese.

- See actual changes, conflicts, and incoming changes across registered working copies. Line-ending-only changes appear separately and are excluded from the initial commit selection.
- Inspect aligned diffs, commit selected files, update to a revision, view update results, and handle local edits or checkout from the workspace.
- Browse and search revision history, compare revisions, annotate files, reverse a revision, or restore an individual file.
- Resolve text conflicts in the built-in three-way editor and review binary, property, and tree conflicts.
- Restore a working copy to its state before any local operation from Activity. SvnDock clones the working copy before updates, conflict resolution, reverts and similar edits; the clones last only until the app quits and need an APFS volume.
- Switch between the System, Linear, Raycast and Vercel themes and force light or dark appearance in Settings → Appearance. Status colors stay the same in every theme.
- Use Finder badges and contextual actions. Keep the app available in the background or from the menu bar.

## Install or upgrade

SvnDock requires macOS 14 or later and Subversion 1.10 or later. Choose the ZIP for your Mac's architecture from the repository's Releases page. Packages are ad-hoc signed for personal and team use. macOS may ask you to approve the app when you open it.

1. Quit SvnDock if it is running, including any preview or 0.5.0 build. Unzip the downloaded package and replace `/Applications/SvnDock.app`.
2. Open the installed app. On the first production launch, SvnDock merges missing enabled working copies from 0.5.0 into the current list. Open Activity to find the backup folder for the old registry and drafts. Its default location is `~/Library/Application Support/SvnDock/Legacy-0.5-backup/`.
3. From SvnDock's Finder settings, open macOS extension settings and enable **SvnDock** under Finder extensions. Turn off **SvnDock Preview** if you enabled it before. Confirm that badges appear and a Finder action opens the expected working copy.

The production app shares `~/.subversion` with the SVN command line. It uses your existing certificate trust, sign-in cache, auto-props, global ignores, and proxy settings. SVN handles remembered logins using the Keychain and its auth cache.

In a combined text and property conflict, the SVN command line may omit the path to a `.prej` reject file. That file can still appear under unversioned items.

## Build and verify

Install Xcode 27.2, XcodeGen and Subversion. From the repository root, run the following commands.

```sh
Scripts/check-source.py
Scripts/test.sh
Scripts/test.sh -c release
Scripts/build.sh
```

The build prints the path to the signed app under `.build/app/`. Tests use disposable repositories, an isolated home and private SVN configuration. Every push to `main` that changes more than documentation runs the release workflow: it picks the next patch version after the newest `v*` tag, tests and packages that commit, and publishes it as a tagged release. Raise `MARKETING_VERSION` in `project.yml` to start a new minor or major version.

See the [architecture](Docs/Architecture.md), [design](DESIGN.md), [rebuild specification](Docs/Rebuild/README.md), and [contribution guide](CONTRIBUTING.md).
