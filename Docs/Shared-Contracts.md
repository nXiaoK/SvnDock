# Shared Finder wire contracts

`SvnDockContracts` contains Foundation-only values shared by Core, Finder and
the Agent: registry roots/documents, badge names, command names and schema/file
constants. Core and Agent retain their existing public names through aliases.
Working-copy conversion, status mapping, path validation and Finder presentation
remain in their owning process modules.

The shared registry fields retain their existing JSON rules: `id` is a UUID,
`path` is a string, `displayName` is optional, and `enabled` is a required Boolean.
A default initializer value does not make a missing JSON `enabled` key valid.
No fields are added to serialized roots, and no badge or command raw value
changes. The aliases preserve source APIs; this project does not promise a
drop-in binary ABI for previously compiled Core frameworks.

These similarly named transport adapters intentionally remain separate:

| Adapter | Core | Finder | Reason |
| --- | --- | --- | --- |
| Command timestamp | Required `Date`; store encoder writes ISO-8601 | Required UTC timestamp `String` | Plain `JSONEncoder` has different behavior for `Date` and `String`; merging would alter the public encoding contract |
| Command construction | Configurable schema/source, with current defaults | Schema 1 and `finder-extension` fixed by its initializer | Keep untrusted Finder construction separate from Core validation and negative-schema tests |
| Badge timestamp | Required `Date` | Optional diagnostic `String` in legacy snapshots | Missing/invalid historical timestamps must retain the Finder reader's stale/unknown behavior |
| Badge ownership | Optional `entryOwners` map in legacy writer data | Reader-specific owner checks and active-registration filtering | Keep cache trust and migration validation at the reader boundary |
| Badge freshness | `[String: Date]?` | `[String: String]?`, parsed with fractional/plain ISO-8601 fallback | Preserve null, legacy and failure paths |
| Schema 2 shards | Typed badge records with custom compact array encoding | Bounded raw record decoding followed by validation | Preserve the existing malformed-record rejection and migration rules |

The portable-account directory resolvers also remain with their process storage
implementations. They perform account/filesystem validation and expose different
error types; they are not JSON value contracts.

The raw queue helpers on `FinderSharedStore` remain public for compatibility.
Repository searches found `enqueue`, `loadCommands`, `loadCommand` and
`removeCommand` in Core XCTest/smoke fixtures that construct malformed,
duplicate or interrupted queue states; they are not the App/Agent execution
entry points. `writeBadgeSnapshot` creates legacy migration fixtures, and
`loadBadgeSnapshot` verifies owner/nested-root recovery. Removing these APIs
would require replacing those fixtures and an explicit public API transition.
Production execution continues through `FinderCommandQueueCoordinator`.

SwiftPM and XcodeGen link the shared module statically. The manual builders use
`Scripts/lib/build-contracts.sh` to compile one object for the requested SDK and
architecture, then link it into the Finder executable. Portable packages still
contain only the App and Finder Mach-O executables, with their existing signing
and distribution modes.
