# Task Manager Apple App

> **Independent connection selection (next client version):** iPhone, iPad and
> Mac Catalyst choose Normal connection or iCloud Bridge explicitly in
> Connect to Server. Normal is the migration default; previous automatic
> fallback preferences are ignored. The last successful selection is stored
> per device and exact saved profile. Bridge does not probe, reconnect through,
> or materialize the normal route; Normal does not submit Bridge requests.
> Both keep the original synced server route and credentials, since those
> specify the Mac companion's path to the server. Existing pending-operation
> fences remain in effect across selections. Interactive WebViews and live
> streaming still require the user to choose Normal. Older build descriptions
> below are historical and do not describe this independent selection.


A native SwiftUI client for talking to agents on a Task Manager server. A new workspace opens **Home**; switching back from the background preserves the active tab. On iPhone, open **Chats** to choose a conversation, read earlier turns, send a message or create an SDK conversation. Long-press a session to rename or star it. The list menu filters starred sessions and switches servers. **Tasks** shows progress, recent logs and todos.

In a chat, open **Conversation actions → Session information** to choose a model, select a supported 1M context window, inspect token and cost breakdowns, or request compact. Controls follow the selected runner’s advertised capabilities.

### Adaptive native surfaces

All screen layouts use the same system semantic palette
(`WorkspacePanePalette.native`): secondary system background for directories,
system background for reading surfaces, system grouped background for panels,
and secondary system grouped background for cards. Width and fold posture
change the geometry, not the palette. Independent plugin pages and settings
inherit the same environment. Split directories use a neutral canvas and a
readable accent-tinted selection; never rely on white selected text against a
translucent highlight. Keep the material toolbar and keyboard's safe areas intact.

### Native-first plugin navigation

A plugin's web URL identifies its page; it does not require a browser. Plugins
Launch/Manage, notification Open actions, and links opened from native content
or scoped web pages share the plugin destination registry in
`ScopedPluginRoute.nativeDestination` and the presentation switch in
`WorkspacePluginPage`. Notebook and Sentinel Probe have independent native
SwiftUI workspaces. Notebook's existing `#note=<id>` links open the exact
note; Sentinel Probe's existing notification URL opens its probe directory.

Register new high-frequency plugins by their exact server plugin identifier
and supported UI entry/deep-link format in this registry. Keep the existing
server API, typed client and connection/authentication settings. Unknown
plugins retain the current scoped, immersive WebView; external origins,
API endpoints and attachment/resource URLs are not promoted to native plugin
pages. Preserve the configured server's proxy mount and the existing
service-loopback alias handling. Native navigation must never grant a WebView
cross-plugin HTTP access or automatically execute an operation.

On Apple Silicon macOS, run `bash scripts/prepare-embedded-tailscale.sh` once after a clean checkout and whenever the pinned SDK changes. This prepares the dependency in the checkout without installing a system VPN or changing system-wide settings. Xcode Cloud runs the same script after cloning.

Open `TaskManager.xcodeproj` on a Mac in Xcode 27.3 and select the **TaskManager** scheme. The build uses the iOS 27.3 SDK and supports deployment to iOS 18 or later. Enter a reachable backend address in Settings — `http://` and `https://` (IP or hostname) are both accepted. Plaintext HTTP shows a non-blocking warning. HTTPS certificate chain and hostname are always verified by the app (`SecTrustEvaluateWithError`), redirects are never followed, and the credential is attached only to the exact same origin (scheme + host + port) you typed — never downgraded to HTTP or forwarded to another host. Credentials are stored in Keychain per server. **Open Demo Workspace** opens an in-memory task and todo demo.

**Transport policy.** The app ships **no App Transport Security relaxation** — no `NSAllowsArbitraryLoads`. The two schemes take deliberately different transports:

- **`https://`** goes through URLSession under the full system ATS policy, plus explicit `SecTrustEvaluateWithError` trust evaluation in the session delegate (chain + hostname), refused redirects, and same-origin credential scoping in `makeRequest`. This is not a claim that ATS is "equivalent" — system ATS remains fully in force and the app adds checks on top of it.
- **`http://`** goes through a dedicated raw-TCP HTTP/1.1 engine (`PlainTextTransport` on Network.framework) that never touches URLSession, so ATS never applies and does not need to be relaxed. Requests are built by the same `makeRequest` URLComponents path as everything else, so the typed **path prefix is preserved** and the credential only ever goes to the typed origin. The engine follows no redirects (a 3xx surfaces as an error), bounds every connect/send/receive with a timeout, treats EOF before a complete body as an error rather than a partial result, and de-frames HTTP bodies (Content-Length, chunked, read-until-EOF) before handing out complete UTF-8 lines — multibyte text split across TCP segments is reassembled, never truncated. It is the only path with no transport security, which is exactly what the Settings warning tells the user before they connect. Local `http://127.0.0.1` fixtures additionally work under `NSAllowsLocalNetworking` (loopback only, also no arbitrary-host relaxation).

See [device and API acceptance](ACCEPTANCE.md) for the evidence checklist.

A send shows your own bubble immediately, streams partial replies as a transient preview in the same conversation, and keeps exactly one row per turn when the formal message lands. A dropped live feed reconnects on its own (2/4/8/16/30 s backoff) and catches the history up; a failed send offers Retry and Edit. The synthetic latency fixtures behind these checks live in `ClientTests/chat_host.py` (`latency-echo`, `latency-fail-once`, `latency-fail-always`, `latency-drop`, `/bounce`); `python3 ClientTests/test_chat_host_latency.py` self-checks them without a Swift toolchain.

Chat titles stay visible while you scroll. Loading earlier messages preserves the visible reading position; live replies only follow automatically when you are already following the end. Within the current group or filter, the conversation list uses the desktop categories Attending, Working, Watching, Finished, Idle, and Ended. The open chat updates from its live feed, and the foreground list refreshes in the background. Finished means completed work not yet seen, and is remembered locally per backend.

Supported task notices render as native cards. Tool calls appear in order as collapsed read-only records, with results matched by call ID. Open a record to inspect the input and textual output; it never executes the recorded command. Queued messages appear under the queue badge, send in order when the server is ready, and can be recovered from the end of the queue for editing or cleared with confirmation.

## Client checks

Run `scripts/check-client.sh` from a fresh macOS checkout using the Xcode 27.3 Swift toolchain. To choose a compiler set `SWIFTC` to its executable. The script parses the Apple source and compiles and executes the shared client tests. All test requests are intercepted in process. No server, secrets or third-party package installations are needed.

On Linux, `scripts/check-controls.sh` runs the Swift API client against two synthetic HTTPS profiles with overlapping session IDs. It uses Python 3, OpenSSL, curl and a private mount namespace (util-linux with unprivileged user namespaces and the Debian-style CA bundle path). Its short-lived CA is trusted only by that test process tree.

On a Mac with Xcode 27.3 selected, install compatible simulator runtimes for a standard iPhone 17 and iPhone Duo. Run `scripts/check-iphone.sh` to compile the unsigned device target and exercise the HTTPS chat, session controls and task/todo flows on both simulators. The optional GitHub Actions workflow runs only on explicit manual dispatch. It uses a standard GitHub macOS runner and requires Xcode 27.3 on that image. See [device acceptance](ACCEPTANCE.md) for the interactive checks.

## Install on your iPhone

Add your Apple Account under Xcode Settings, select your own team under **Signing & Capabilities**, connect and trust the phone, enable Developer Mode when prompted, and run the scheme on the phone. Keep the bundle ID `com.california3.taskmanager` and the same signing team for subsequent installations.

A free Personal Team provisioning profile expires after seven days. Run from Xcode again to reinstall with fresh provisioning. Paid program members can register their device, archive for a physical-device destination, export an Ad Hoc build in Organizer and install that signed IPA using Apple Configurator or Xcode. Check the expiration date of the actual profile and renew and reinstall before it expires. [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [Ad Hoc profiles](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile)

## TestFlight release

Follow the [release checklist](AGENTS.md) before and after every internal TestFlight upload. Upload success alone is not a successful distribution: verify the exact build's export-compliance status and the intended tester group.

## Platform scope

The current project targets iPhone and iPad. iPad split-screen acceptance and a native macOS target are pending. The distribution app icon is pending. Chat supports text turns, SDK and Codex sends, paging, live updates, message pins, fork and usage inspection. Plugin-specific content, permission answers, attachments, per-session unlocking, and comprehensive runner controls remain open.

### Connection-method regressions
`bash scripts/check-proxy-route.sh` runs local synthetic HTTP CONNECT and SOCKS5 checks, including authentication and TLS trust. For simulator-only end-to-end checks, `ClientTests/server_proxy_host.py`, `ClientTests/server_loading_host.py` and `ci_scripts/chat_host.py` provide synthetic servers. The new connection tests skip when their explicit local fixture environment variables are absent. To test the embedded SDK against a synthetic Tailnet, copy `ClientTests/taskmanager_app_fixture_test.go` to a temporary checkout at the pinned libtailscale revision (never a real Tailnet), generate a test-only TLS cert/key in an isolated fixture directory, and run its `TestServeTaskManagerAppFixture` with `TM_APP_FIXTURE_DIRECTORY` and `-tags ts_omit_logtail`. Pass the fixture's `control` URL as `TEST_RUNNER_TM_TAILNET_LOCAL_TEST_CONTROL` to the iOS simulator test. The fixture terminates when its directory receives a `stop` file. Do not save generated fixture credentials or private keys in this project.


### iCloud Bridge cache (Build 110 / Mac Bridge 4)
- Mac refreshes the lightweight session roster every 8 seconds (when reachable),
  samples the current/viewed sessions in fair batches, and publishes a separate,
  authenticated encrypted record for each exact state/history read. Independent
  records no longer overwrite other sessions; only changed records (or a bounded
  freshness renewal) are uploaded. The current server history API has a
  before-cursor, not a verified after-cursor; the host still samples the latest
  50 events and the app merges canonical event changes by ID. Do not claim an
  upstream delta protocol.
- Tasks/Todos/notifications are refreshed at the heartbeat cadence (~30 s);
  groups/files/newest Wiki inputs at ~60 s; Wiki metadata first 200, skills and
  metrics at ~180 s. Actual periods depend on server and CloudKit availability.
  Wiki's first 200 are a marked partial index; full results/search remain
  available. Credentials, control preflights, attachments and mutations are
  never proactively cached.
- The app begins read-only batch prefetch from the roster, prioritizes local
  memory and refreshes visible lists, without queuing prefetch operations.
  Direct routing still takes precedence when reachable; writes retain the
  existing non-replaying request/receipt path. Misses retain a live read fallback.
- All snapshot keys are credential/route bound, opaque HMAC names, existing
  private CloudKit schema, bounded cache age and retention. No backend changes.

### Mac Bridge diagnostic window (Build 5)
Open **Open Logs** in the Servers window or **Logs…** from the Bridge menu bar.
The native window shows the newest 1,000 in-memory events for the current
launch: server fetch duration, bounded-cache misses, roster size, successful
CloudKit publication and skipped unchanged snapshots, request receipt states,
health/connection and retention events. Filter by server, level or text,
pause the display without stopping the Bridge, or copy the filtered logs.
Each record uses an opaque short server label; no credentials, raw URLs,
session IDs, message bodies, file names or server response bodies are logged.
Sanitized events also appear in macOS unified logging under the Bridge
Diagnostics category. No diagnostic log is uploaded by the Bridge.

### Bridge 6 / Apple Build 111: versioned cache and diagnostics

- **Large reads:** Mac accepts bounded typed presentation snapshots up to 8 MiB
  per logical result. It encrypts a versioned manifest and content-defined
  32–192 KiB blocks (ZLIB when smaller). The manifest is committed only after
  its referenced blocks; verified changed blocks are batched and unchanged
  blocks reused. Read batches assemble at most 32 MiB of changed payload.
  Exact route, bridge, credential proof, read key, version and digests are
  checked before rendering. Existing private CloudKit record types/fields and
  acknowledged-data retention remain in use. Older small Build 110 records
  remain best-effort compatible; larger reads require the new client.
- **Cache misses:** a typed native read above the old 350 KiB inline envelope
  limit and at most 8 MiB can use the existing authenticated encrypted asset
  receipt. Ordinary file export, authorization, state checks and mutation
  handling remain separate and unchanged. Beyond the bound, refine a query
  or use the normal connection.
- **Mac scheduling:** active sessions rotate fairly, with priority for replying
  and recently viewed/sent sessions. Adaptive batches target 3–6 sessions and
  bounded speculative fetch concurrency leaves room for user operations.
  Failed list prefetches back off up to five minutes instead of repeatedly
  reading an oversized response at every heartbeat. Query the current server
  latest history page authoritatively: its existing pagination supports
  `before`, not a verified `after` cursor. Delta transfer occurs at the
  CloudKit block layer; UI reconciliation still merges canonical event IDs.
- **Mobile presentation:** exact permitted lists and latest session history
  can be retained as encrypted, device-only cache entries (maximum 64 MiB
  physical cache, 256 files, per-resource freshness bounded by 540 seconds).
  The AES-GCM key is device-local Keychain material, never synchronized.
  Account, route and credential changes or mutations invalidate the cache.
  Present a valid local snapshot only after the configured normal route has
  established a network outage; authentication and TLS failures never
  fall back. Revalidate a local baseline using batched encrypted manifests
  and only fetch missing changed blocks.
- **Change detection:** use foreground exact-key version checks, batched
  prefetch, and local cache notifications. Apple's CloudKit zone subscription
  and change-token mechanism is a future push option; the app does not claim
  silent push delivery without APNs/background capability and testing.
  See [Apple Remote Records](https://developer.apple.com/documentation/cloudkit/remote-records).
- **Diagnostics:** Mac Bridge Logs show logical payload, changed/renewed
  snapshots, read/queue/publish phases, backoffs and cumulative ciphertext
  bytes/blocks, without sensitive data. The connected client's Servers →
  Bridge Diagnostics page shows memory/disk/iCloud hits, fallback reads,
  encrypted record payload bytes (not total transport overhead), block reuse,
  last fetch/cache age, errors and local disk usage. Clear only on-device
  presentation data there, never server data or the reliable write journal.

### Bridge 7 / Apple Build 112: Wiki presentation
- Keep the first 200 directory entries warm as before. Also sample the first
  12 readable article bodies in directory order, with an individual 512 KiB
  speculative size cap and two concurrent fetches. Publish verified encrypted
  snapshots in a batch, on the low-frequency Wiki directory cadence. No
  speculative task delays the Bridge heartbeat; misses and larger articles
  continue to use the existing live read path.
- Mobile prefetches article snapshots from the directory, retains them in its
  encrypted local presentation cache, and bypasses the unrelated roster
  prefetch wait when opening Wiki. The selected article refreshes on cache
  notifications and the foreground refresh interval. Editor preflights use
  a separate live read key and never use a cached page to authorize a write.
- While the app is active, a lightweight route-state poll schedules a single
  authenticated recovery probe after the normal 45-second outage backoff,
  even on low-refresh pages. A successful probe restores configured direct
  routing; late Bridge receipts cannot roll that status back. A rejected
  credential or TLS error remains fail-closed. An already queued write is
  not repeated. A recovered transcript rechecks live lifecycle before
  reopening its stream; paused sessions never resume automatically.

### Apple Build 113: session lifecycle and structured messages
- Create explicitly starts a new session once; browsing a previously stopped
  session never opens its start stream without Resume. Authenticated running
  state enables message sending independently of delayed SSE headers. During
  normal-route SSE establishment or reconnect, canonical history is reconciled;
  an unresolved start is bounded and never silently replayed.
- Complete unknown tag envelopes render as a bounded recursive native disclosure
  list, preserving ordered mixed text, attributes, sibling tags, Markdown and
  original text. Existing specialized cards take precedence. Malformed, huge
  or over-deep envelopes and ordinary code examples keep the original prose
  path. No XML entities, HTML or script execution.

### Apple Build 114: chat receipt order and foreground notifications
- Successful message POST acknowledges the local bubble immediately; the
  transcript retains the send position until the matching canonical user
  event arrives. Read-only catch-up runs even when SSE is connected, and
  overlapping authoritative history repairs a delayed user's row order
  without duplication or resending.
- A first-load chat skeleton replaces the spinner after the existing brief
  anti-flicker delay. Existing cached or real content, empty conversations,
  and errors retain their own presentation.
- New server Notifications appear as a native foreground top banner, silent
  on the initial history baseline; tap to open the exact event, dismiss or
  let it expire. The existing authenticated read is polled every five
  seconds on a direct route (Bridge reads less frequently). No OS push
  permission is requested.

### Native record management (Build 131)

Task and Todo detail pages support explicit single-record deletion. Task deletion
does not stop the worker; Todo deletion retains workspace files (no purge).
Wiki supports browsing revisions, soft-deleting real Wiki pages, opening deleted
pages and restoring selected historical versions. Metrics sheets can be deleted
after confirming their fresh full contents. Mail settings supports confirmed
saved account/endpoint and rule webhook tests, and deletion of accounts, rules
and webhook bindings or destinations. These management operations use the
configured normal connection; destructive operations are not queued through
iCloud Bridge. Existing record-reading, creation and editing routes are unchanged.
The Web service remains the reference at version 6.6.2 and is not modified.
