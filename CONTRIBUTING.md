# Contributing to SvnDock

Read [AGENTS.md](AGENTS.md) and the [rebuild specification](Docs/Rebuild/README.md) before changing the app. Use Swift 6 strict concurrency and keep the interfaces between the engine, feature models, views, and Finder support in the documented direction.

## Build and test

Use Xcode 27.2, XcodeGen, and Subversion. From the repository root, run the relevant checks below.

```sh
Scripts/check-source.py
Scripts/test.sh
Scripts/test.sh --filter TestName
Scripts/test.sh -c release
Scripts/build.sh
```

Use disposable fixtures from `Scripts/fixtures/make-fixtures.py`. Tests run in temporary directories with private SVN configuration and injected app paths. Verify UI changes using offscreen snapshots. Keep repository URLs, credentials, personal paths, and identifying data out of tests, screenshots, and reports.

## Release

Every push to `main` that changes more than documentation runs the release checks and publishes the ZIP, its checksum, and package metadata under the next patch version after the newest `v*` tag. `MARKETING_VERSION` in `project.yml` is the minimum release version; raise it for a new minor or major version. Release packages use ad-hoc signing. See [build and packaging](Docs/Rebuild/03-Architecture.md#8-构建与打包) for the isolated build and self-check.
