# Task Manager Apple App

A native SwiftUI client for talking to agents on a Task Manager server. On iPhone, open **Chats** to choose a conversation, read earlier turns, send a message or create an SDK conversation. Long-press a session to rename or star it. The list menu filters starred sessions and switches servers. **Tasks** shows progress, recent logs and todos.

In a chat, open **Conversation actions → Session information** to choose a model, select a supported 1M context window, inspect token and cost breakdowns, or request compact. Controls follow the selected runner’s advertised capabilities.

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
