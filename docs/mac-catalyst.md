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
  physical-key handling.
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
- The conversation title/status island is an interactive overlay in the
  detail pane, aligned with the top native menu. It is not exported as a
  window toolbar item; transcript scrolling and notices remain independent.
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
- Native Mac archives are separate from the iOS archive. Verify the
  actual signed app including both binary architectures, runtime loader
  path, sandbox, iCloud and keychain entitlements, and export-compliance
  declaration, and Mac-only LSApplicationCategoryType (productivity). Review the Mac platform and internal tester eligibility
  in App Store Connect before distribution.
- Do not replace or delete an installed iPad-compatible copy to test a
  new Mac archive. Verify supported data continuity and authenticated
  iCloud / Bridge / Tailscale behavior before rollout. No public App Store
  release or external distribution is implied by local testing.
