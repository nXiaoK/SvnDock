# SvnDock architecture

SvnDock is a macOS workspace built with SwiftUI and native AppKit controls. XcodeGen assembles the app and its Finder Sync extension. SwiftPM defines the library and test targets.

| Module | Responsibility |
| --- | --- |
| `SvnKit` | Run the SVN CLI, parse responses, log diagnostics, coordinate per-working-copy reads and writes |
| `CompareKit` | Compare text and compute three-way merges in Swift |
| `SvnDockShared` | Store registrations, Finder badge snapshots, and command files |
| `SvnDockFeatures` | Own observable workspace, history, conflict, and activity state |
| `SvnDockUI` | Render the workspace, settings, comparisons, and merge editor |
| `SvnDockFinderSupport` | Index snapshots, render badges, and deliver Finder commands |

The app links `SvnDockUI`, which uses feature models and comparison value types. Only the engine launches SVN. The Finder extension consumes shared files and routes commands to the app. Its sandbox exception allows access to the `Shared/` directory.

The app stores persistent workspace state under `State/`. Production SVN processes use the standard command-line configuration. Automated tests supply their own configuration and repositories.

See the [module and build specification](Rebuild/03-Architecture.md), [comparison and merge design](Rebuild/04-Compare-and-Merge.md), and [Finder and migration design](Rebuild/05-Finder-Integration.md).
