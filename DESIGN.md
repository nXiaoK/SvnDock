# SvnDock desktop design

The user's September 2026 reference images define the visual direction for the
native macOS application. They take precedence over the workspace's marketing
design defaults.

- Use a cool, pale blue sidebar, white content surfaces, navy text, and a vivid
  blue accent (`#2B66FF`). Support dark appearance with the same semantic roles.
- Use one native compact window toolbar for commands and search. Show the
  working-copy name as the navigation title and its branch, baseline revision,
  and refresh time as a one-line subtitle. Keep native window controls and
  resizable repository / file / inspector columns.
- Use 8–12 pt corner radii, quiet 1 pt borders, and blue selection fills. Avoid
  decorative shadows inside document panes.
- Use the system font: 14 pt file titles and 12–13 pt body and metadata, with an
  11 pt minimum. Workspace filters replace the large section heading. Use a
  12 pt monospaced font for code with aligned line numbers.
- Space related elements by 4–8 pt, controls by 12 pt, and sections by 16–24 pt.
- Keep file names in the normal text color. Use fixed-width letter badges for
  status: amber M, green A, red D/!/C, indigo R, and gray ?/I. Suppress repeated
  inherited addition, deletion, and unversioned badges. Full status names remain
  in tooltips and accessibility labels. Match Finder hues; green + and green
  checkmark badges distinguish added and clean items. Accent blue is reserved
  for focus, selection, primary actions, and links. Provide higher-contrast
  variants and readable text in both appearances.
- Use a shared 28 pt segmented control with a quiet accent selection fill,
  borderless 28 pt toolbar icon buttons, and dismissible one-line banners.
  Document panes use flat surfaces without decorative gradients or shadows.
- Keep chrome compact: one status filter row, an optional one-line notice, and
  at most 90 pt above inspector content. Put paths and metadata in an information
  popover. Show operation records in the toolbar; the bottom notice is transient
  for success and persistent for unreviewed failures or uncertain results.
- Commit uses a spacious sheet with a message, explicit file selection, and a
  real file diff preview. Keep primary actions at the lower right.
- Commit diff can expand into a focused reading layout within the same sheet.
  Preserve the draft, file inclusion, diff mode and text size. Escape returns
  to the commit form. Offer file navigation and 10–20 pt diff text sizing.
- The complete visible button bounds must respond, including padding and
  space between icons and labels. Put hit shapes after label layout, keep
  decorative overlays noninteractive, and show hover/pressed/disabled states.
- Match reference styling without inventing repository data, authors, line
  counts, recent projects, AI services, or unsupported merge functionality.
- Preserve keyboard navigation, multi-selection, resize behavior, accessible
  labels, operation disabled states, and destructive-action confirmations.

Shared implementation tokens and controls live in `StatusVisuals.swift`.
