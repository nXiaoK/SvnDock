# SvnDock design

The workspace uses a three-column layout. The sidebar shows each working copy with its change and conflict counts. The center lists changes or revisions, and the detail pane follows the selection. The activity panel keeps server errors and operation outcomes in the workspace.

Changes are grouped by what the developer can act on. Line-ending-only differences have their own section and are excluded from the initial commit selection. The commit composer shows the selected scope. Aligned native text views support side-by-side review and a three-way merge editor.

The [product and interface specification](Docs/Rebuild/02-Product-Design.md) describes these workflows, visual tokens, and keyboard and accessibility behavior. The [mockups](Docs/Rebuild/mockups/) illustrate the workspace and merge editor. Test snapshots capture the running views in offscreen windows.
