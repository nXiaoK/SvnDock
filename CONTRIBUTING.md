# Contributing to SvnDock

Thank you for helping improve SvnDock. Small, focused changes with a clear
reason and reproducible verification are the easiest to review.

## Before you start

- Search existing issues before opening a new one.
- Use an issue to discuss large UI changes, new dependencies, storage-format
  changes or changes to the Finder/App security boundary.
- Report vulnerabilities privately as described in [SECURITY.md](SECURITY.md).

## Development environment

SvnDock requires macOS 14 or later. The tested development setup uses:

- a Swift 6 toolchain;
- full Xcode for XCTest, Finder extension and signing work;
- Subversion 1.14 for integration testing;
- XcodeGen when generating `SvnDock.xcodeproj`.

The package and generated Xcode project use Swift 6 language mode. Release
verification also treats concurrency diagnostics and other warnings as errors.

## Build and test

Run these checks from the repository root:

```sh
swift build --disable-sandbox -c release \
  -Xswiftc -swift-version -Xswiftc 6 \
  -Xswiftc -strict-concurrency=complete \
  -Xswiftc -warnings-as-errors
swift test --disable-sandbox
python3 Scripts/check-test-registration.py
python3 Scripts/test-core-integration.py
bash Scripts/test-app-regressions.sh
bash Scripts/test-finder-regressions.sh
bash Scripts/test-portable-shared-directory.sh
swift run --disable-sandbox -c release \
  -Xswiftc -swift-version -Xswiftc 6 \
  -Xswiftc -strict-concurrency=complete \
  -Xswiftc -warnings-as-errors \
  SvnDockCoreSmoke
plutil -lint \
  SvnDockApp/Resources/Info.plist \
  FinderExtension/Info.plist \
  SvnDockAgent/Info.plist
```

Real SVN integration checks must use a disposable repository and working copy.
Never point a destructive test at a production working copy.
`test-core-integration.py` creates and removes its own general, conflict and
historical repositories; no existing working copy is required.

On Command Line Tools installations without XCTest, the App and Finder
regressions can also run with `bash Scripts/test-app-regressions.sh` and
`bash Scripts/test-finder-regressions.sh`. These execute the regression checks
without launching the GUI; they do not replace the full XCTest suite.

## Pull requests

These steps apply to external contributors. Workspace automation follows the
standing local commit, package and push authorization in [AGENTS.md](AGENTS.md);
that authorization does not require external contributors to push to `main`.

1. Create a branch from `main`.
2. Keep the change focused and include tests for behavior in `SvnDockCore`.
3. Preserve the Finder boundary: the extension must not run SVN, perform
   network work or handle credentials.
4. Do not use shell command construction for SVN. Pass an executable URL and
   argument array through the existing process layer.
5. Update both READMEs when user-facing behavior or requirements change.
6. Include verification steps and screenshots for visible UI changes.

Logs, fixtures and screenshots must be scrubbed of credentials, repository
URLs, account names and personal filesystem paths.

## Packages and releases

From a clean committed checkout, run `Scripts/package-dist.sh` to create a
versioned App, ZIP, checksum and source manifest under `dist/`. Older packages
are preserved unless retention is explicitly requested with `--keep N`.
Build numbers derive from the complete Git commit count; use full history in
release checkouts. Increase `MARKETING_VERSION` in `project.yml` before tagging
a new version. Public prerelease builds run on matching `v<version>` tags or an
explicit workflow dispatch. Branch pushes and pull requests run CI.

Developer ID signing, provisioned App Groups, notarization and stapling remain
unverified and require the maintainers' Apple Developer credentials. Ad-hoc
package verification does not establish Gatekeeper trust.

By submitting a contribution, you agree that it may be distributed under the
repository's [MIT License](LICENSE).
