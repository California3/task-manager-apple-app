# Mac Catalyst workspace

Task Manager uses the same Apple frontend target, bundle ID, server APIs,
native component palette, and iPhone/iPad layouts. Mac Catalyst uses the
Optimize for Mac idiom (device family 6) with both Apple Silicon and Intel
architectures. The existing iOS app and standalone macOS Bridge keep their
respective build settings and frameworks.

## Build locally

Use the Xcode installation selected for the project, on Apple Silicon.
The mobile dependency preparation and TestFlight workflow are unchanged:
`scripts/prepare-embedded-tailscale.sh` still builds only the iOS and iOS
simulator variants. Before a Mac Catalyst build, run:

```sh
scripts/prepare-catalyst-tailscale.sh
xcodebuild -project TaskManager.xcodeproj -scheme TaskManager \
  -configuration Release -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
  -derivedDataPath DerivedData/mac-catalyst ONLY_ACTIVE_ARCH=NO build
scripts/check-catalyst-frameworks.sh \
  DerivedData/mac-catalyst/Build/Products/Release-maccatalyst/TaskManager.app
```

The Catalyst preparation script verifies the existing Go toolchain and
upstream revision. It adds a universal `ios-arm64_x86_64-maccatalyst` variant
and verifies the iOS and simulator executables were not changed. The
framework and marker are ignored by Git. On a machine where Xcode hasn't
yet provisioned the existing app identifier for Mac Catalyst, the
account holder must authorize automatic signing before using
`-allowProvisioningUpdates`.

## Desktop behavior

- Keep the existing native content, side rail, split panes, floating title
  and composer design. Use native-scale type and controls rather than a
  scaled iPad process.
- Catalyst uses native tab containment with a hidden system tab bar and the
  existing sidebar rail. This prevents hidden screens from exporting a
  stale navigation title or toolbar. Tab detail states and Chat drafts
  remain intact.
- Workspace menu: Command-1 through Command-5 switch Home, Chats, Wiki,
  Tasks and More; Command-comma opens connection settings. Bottom search
  fields receive focus directly on Mac; desktop input uses the existing
  physical-key handling. Draft text, selection and staged attachments are
  isolated per server and session rather than invalidating the root workspace
  on each edit. Let UITextView own IME marked candidates; publish committed
  text and final selection only, suspend completions and keyboard submission
  while composing, and coalesce repeated size invalidations. Explicitly
  clicking Send, Queue or Fork commits the native candidate before dispatch;
  never treat Return used to select a candidate as a send. Exercise marked
  text with the synthetic simulator probe in addition to actual Mac typing.
- Mac Catalyst initially permits one workspace window; independent scenes
  cannot safely share a single embedded Tailscale state directory. Normal
  resize and fullscreen are supported without creating additional nodes.
- Plain directory section titles are ordinary, nonselectable scrolling
  heading rows on Catalyst. They use the directory background rather than
  the native pinned-header white strip; iOS sections and sidebar/Forms
  retain their existing system behavior.
- Chats extends its split view to the top of the window and leaves native
  Mac title/toolbar controls system-owned. Tasks secondary actions stay in
  a trailing native menu on Catalyst instead of a standalone title-bar item.
- Desktop grouped/directory surfaces use a single semantic standard material
  with neutral system-color wash; white reading areas/cards stay solid.
  Reduce Transparency uses the original adaptive colors. Native sidebar
  selected glyphs follow background prominence, not the accent tint.
- Preserve the conversation title/status island in the detail pane, aligned
  with the group and session-list headers and the trailing glass menu.
  On Catalyst 134 the system-owned window toolbar intercepted physical
  pointer clicks on the overlay. Use a public UIKit custom `UIBarButtonItem`
  in the navigation item's center group, which Catalyst hosts in NSToolbar.
  Retain the shared SwiftUI capsule and restore the affected navigation item
  on exit; neither the window toolbar nor other columns are replaced. On
  Mac the island always shows the session name and status while scrolling,
  using the same regular glass as the composer; mobile scroll behavior
  stays unchanged. The full-window artifact reader uses the same native
  navigation title and Close cancellation control as PluginWebPage, not
  the session island or a custom centered toolbar item; the artifact list
  remains its original sheet. A covered Catalyst split temporarily projects
  the native two-column toolbar geometry while the artifact reader is open.
  Keep the user's Groups visibility unchanged as the persisted preference,
  restore it only after the reader dismisses, and verify the reader title
  starts at the same native position from expanded and collapsed Groups.
  The original conversation actions and composer Session settings buttons
  also reach the same destination. Do not treat accessibility activation
  alone as a successful physical click.
- App-owned scroll views request UIKit's smaller appearance-aware black or
  white indicators. Native scrolling, dragging and OS visibility policies
  remain unchanged; WebKit and editing views are not restyled.
- The Mac target uses its own sandbox entitlement file. It keeps the
  existing iCloud container and Keychain groups and adds the outbound
  network and inbound listener capabilities necessary for the app-scoped
  Tailscale loopback proxy and user-selected file access. The iOS
  entitlement file is unchanged.
- Do not add or widen other entitlements just to unblock a test.

## QA and release gate

Run functional parity checks independently of visual checks, on the same
source revision and synthetic data. Shared HTTP code is not proof that a
native Mac control invokes it, or that local connection state is identical.

- Chats: use the rendered Mac context menu and editor to rename, star,
  move/unassign groups and create a session; verify the actual server
  receipt and refreshed row/title. Recheck selection and search, including
  a result in an older message. Exercise actual title and five detail
  pages, permission/plan/question cards, regular and marked-IME
  Send/Queue/Fork, worker handoff, stop/retry, attachment and artifact
  navigation; compare corresponding iPhone/iPad entry points.
- Connection state: run the Bridge journal/routing tests with a pending
  send and a recovered authenticated direct connection. Independent title,
  star and source-guarded group setters must not be blocked by that send.
  Pending same-field/legacy unknown mutations remain fenced; never retry
  a message or interaction after an ambiguous receipt. Reconcile receipts
  on their original route identity even after a profile route change.
- For the other tabs, check native Home exact links, Wiki Tools and Pages,
  Tasks/To-dos actions and log/history, More native module/Plugin routes,
  Notebook editing/search, and the platform-specific native toolbar
  menus/keyboard shortcuts. Distinguish actual Mac UI verification from
  shared-code tests, build success, and simulator-only results. Block
  release on reproducible regressions; do not weaken test assertions.

- Run `scripts/check-client.sh` and iPhone portrait/iPad landscape
  regression with the pinned simulator dependency.
- Run `scripts/check-catalyst-tailnet.sh <pinned-libtailscale-checkout>`
  with the exact reviewed Go 1.27.5 toolchain on PATH. This signs a
  **separate** synthetic sandboxed probe and starts a local test control
  server. It verifies Running status, direct TCP and authenticated SOCKS5
  against ephemeral nodes on arm64 and x86_64 (Rosetta where available).
  It does not register a real Tailnet device, use an actual account, or
  touch a running Task Manager server.
- For desktop UI fixtures, compile Debug with the dedicated
  `com.california3.taskmanager.catalystqa` bundle ID and QA-only sandbox
  entitlements, not the production iCloud/keychain entitlements. The
  fixture is unavailable in Release or a production-identifier Catalyst
  build. Confirm keyboard and mouse interactions, Home, Chats
  transcript/selection/draft/interactive cards, Wiki article and retained
  selection, tasks list/details, More/plugin routing, and window resizing.
- A Chat titlebar change must preserve the approved three-column geometry
  and glass appearance in both windowed and fullscreen states: visually
  compare the centerline of the Groups, session-list, title/status island,
  and trailing menu; no extra blank band or staggered header. Click the
  rendered title using the actual mouse/trackpad and verify all five pages
  (Details, Memory, Timelines, Report, Files), then Back and the original
  reading anchor. Also switch tabs and verify their toolbar is unchanged.
  Reject any candidate that trades pointer functionality for layout changes.
- Native Mac archives are separate from the iOS archive. Verify the
  actual signed app including both binary architectures, runtime loader
  path, sandbox, iCloud and keychain entitlements, and export-compliance
  declaration, and Mac-only LSApplicationCategoryType (productivity). Review the Mac platform and internal tester eligibility
  in App Store Connect before distribution.
- Do not replace or delete an installed iPad-compatible copy to test a
  new Mac archive. Verify supported data continuity and authenticated
  iCloud / Bridge / Tailscale behavior before rollout. No public App Store
  release or external distribution is implied by local testing.

### Catalyst performance regression gate

On Build 136 a short symbolicated CPU sample of the installed Mac app exposed
repeated routing identity/Keychain work, roster decoding and SwiftUI layout
work. The source audit also identified title-toolbar rehosting on unrelated
updates and repeated full-window scrollbar styling passes. The fixes keep
the existing layout and glass treatment; they do not disable scroll
animation, reduce transcript history, or relax transport authorization.

- Gate the Catalyst native title configuration on a small presentation key;
  preserve the title's accessibility action and the native toolbar slot.
- Style scroll indicators on window/appearance/tab changes, not every view
  update. Apply the initial Groups preference once.
- Use a passive, last-reconciled route hint for display only. Authoritative
  health recovery, identity checking, actual requests and writes remain
  separate. Forward the display-only request bit explicitly, with live
  controls never consuming the presentation feed.
- Avoid unchanged roster assignments and cache-triggered preview
  invalidation; preserve explicit refresh and per-session update tracking.
- Present Mac panels without waiting for the mobile keyboard reflow. Keep
  mobile keyboard timing unchanged.

Before release, run the shared client suite and device-specific interactive
regressions. Confirm Mac title/Details hit targets, long history scrolling,
interactive cards, queued/forked messages and native mutations using a
synthetic server. Distinguish a successfully built app, a passing synthetic
test, and a measured production performance improvement.
