# iCloud Connect: development design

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


Status: **signed Mac companion and Build 106 internal distribution IPA verified**. Based on Build 105. The physical cross-device test follows TestFlight installation.
The existing Task Manager server and its data format are unchanged. The
native macOS companion, not the iPad-compatible app, is the background host.

## Architecture

- Keep the existing saved-server sync and route-bound authentication.
  Legacy profiles resolve to a deterministic UUID; newer profiles carry a
  persisted UUID without changing their legacy credential key. Address-edit
  migration must preserve identity only when explicitly editing the same
  profile, and must revoke old route authorization on the host.
- Mac Bridge reads the same KVS identifier and migrates secrets into a shared
  iCloud Keychain access group. Both apps must be signed by the same team and
  provisioned for that group; existing Keychain items remain intact. The
  server UUID is an identity, not authority.
- A Mac explicitly enables individual servers. Local grants are never synced
  to other hosts, and a different iCloud account cannot inherit grants.
  Advertising binds both UUID and credential scope; stale heartbeat is not
  an online signal. Do not silently downgrade a configured connection route.
- Normal client transport, including configured proxy and Executor Lock, wins
  over a bridge. Only network unavailability permits a new request to use an
  enabled bridge. Authentication or TLS failure is not a fallback condition.
  Never retry an already-dispatched mutation on another transport.
- Use a private CloudKit zone with an opaque queue. A device-specific random
  AES-GCM key travels through iCloud Keychain, not CloudKit; request and reply
  binding includes the request and bridge identity. CloudKit records carry
  only opaque identifiers, state, times and ciphertext.
- Claim by record change tag before dispatch. Claimed requests are never
  requeued on restart. Uncertain results are displayed as such and require
  reconciliation, not blind retry. Explicit expiration prevents late actions.
- Retention is per bridge server. Purge acknowledged terminal data only;
  do not delete server original data. Unsynced requests are not ordinary
  cache. Attachment transfer and snapshot retention follow the same
  acknowledgement/retention contracts.
- No arbitrary remote URL, custom authorization header, Terminal, or
  unrestricted HTTP relay. Every supported operation is reviewed and typed.
  Full native page API parity is a future expansion; this first internal beta is explicitly scoped. WebView/streaming remain unavailable
  in bridged mode and should use the existing path when available.

## Implemented and verified locally

- Native macOS companion target, multi-server enablement, shared profile
  creation/editing, per-server/default retention and cache controls. The
  pinned macOS arm64 Tailscale framework builds and links.
- iOS server connection discovery, status and automatic fallback for
  supported native requests, durable local pending-operation journal, scoped
  mutation catalog and safe re-probe, asynchronous chat history refresh.
- Encrypted, authenticated chunked attachment download (up to 32 MiB),
  including mail, workspace and global file routes. Web pages and live
  streams require the original connection.
- Both unsigned targets build; the native API and bridge protocol, cipher,
  journal, read/write catalog, routing, and file cipher fixture tests pass.
  An iPhone Air simulator UI test passed exact profile discovery and the
  fallback toggle. These tests do not establish live CloudKit functionality.
- Signed Mac builds passed synthetic Development and Production private
  CloudKit request/claim/completion/ack, encrypted file transfer, discovery
  and cleanup. The Production fixture also passed real shared Keychain
  write/read/delete using only a fresh random synthetic key.
- The CloudKit container is provisioned with both record types, all needed
  indexes and no public database read, create, or write grants for either
  type. Production schema deployment succeeded.
- Deferred route bootstrap tests passed: a network-unreachable gateway can
  use an exact synced profile, but no raw request can escape a placeholder;
  authenticated route recovery materializes the original client, and an
  authentication rejection cannot be bridged. The current iOS simulator
  build and complete client regression suite passed.
- A signed non-debug production-environment Mac companion was installed.
  Its UI launch verification was interrupted; no real server was enabled.
- Deferred normal-route recovery now shares one active bootstrap across
  concurrent callers; return values and staged attachments are rejected if
  the iCloud account or profile authorization changes while awaiting a reply.
  Host grants require the exact current UUID, credential scope and account
  both before and after asynchronous work. Synthetic routing tests, profile
  grant tests, proxy HTTP/SOCKS5 and TLS tests, iOS Simulator build and signed
  Mac Release build all passed. The hardened signed companion was updated
  in place without restarting a running app or altering saved user data.
- Mac queue work is scheduled independently of health and retention work.
  A bounded least-recently-scheduled queue allows four different server
  UUIDs concurrently but never overlaps requests for the same UUID. Exact
  route-scoped queue queries are oldest-first and process bounded batches.
  Recovery queries only expired/stale routes and exclude the live claim.
  Independent snapshot, receipt and attachment TTL queries avoid starvation
  when older retained records fill the first page. Manual acknowledged-cache
  clearing works even when the server is offline, without resetting the
  global sweep. Production signed synthetic tests passed exact scope,
  stale claim exclusion and recovery, expiry, asset-only TTL and receipt
  preservation, shared Keychain and exact synthetic cleanup.

## Last integration checks and future work

1. The initial configured-route failover is tested for known network outages.
   Expand scoped native operation parity, explicit capability notices, and
   address edit/rebind migration in future iterations. Authentication failures
   and ambiguous Tailnet state remain fail-closed.
2. The host scheduling, account changes, retention, stale claim recovery and
   exact fixture cleanup passed synthetic tests. Confirm with actual devices
   without issuing unapproved mutations to real servers.
3. Obtain the account owner's authorization to provision the CloudKit
   container and common Keychain group. Proposed container:
   `iCloud.com.california3.taskmanager`. Use its private database.
   The signed companion and frontend must have matching team, group,
   container and environment; verify actual provisioning and signatures.
   Mac provisioning, signing and synthetic tests finished. The owner manually
   associated the mobile App ID with the shared CloudKit container; Apple
   Developer confirmed one enabled container. Regenerate signing profiles
   before archiving and verify the exported production entitlements.
4. Development and Production schema and synthetic lifecycle are verified.
   The new iOS profile, archive and exported Build 106 IPA were verified with
   Production CloudKit, the app's legacy and shared Keychain groups, existing
   KVS identifier, embedded Tailscale framework and RPATH. Complete native
   client regression passed. Real cross-device sync/discovery still needs
   the installed TestFlight build and an explicitly enabled Mac server.
5. Verify real signed companion and iPhone/iPad, including exact profile
   matching, normal route preference, non-replay of ambiguous mutations,
   safe retention and no cross-account or cross-route authorization.
6. Integrate with the latest main and keep the normal release checkout
   clean until validated. Publish an internal TestFlight build only after
   regression and live CloudKit validation. Install the separately signed
   companion on the Mac; no external release without a new request.

## First internal test

1. Open **Task Manager Bridge** on macOS, enable Sync Saved Servers and enable
   Bridge for a server you have permission to access. Keep the Mac online.
2. Update Task Manager through internal TestFlight. Use the same iCloud
   account and enable Saved Server synchronization.
3. Select that exact server configuration. With the normal configured route
   available, Connection remains Connected. When that route genuinely cannot
   connect, an enabled and reachable Mac Bridge may show Bridged.
4. Test reading a conversation and an ordinary acknowledged request. Results
   are asynchronous, not live streaming. Terminal and embedded web views
   require the original connection. Never blindly resend a pending operation.

### Build 107: production discovery correction

Production CloudKit validation reproduced CKError 12 from the old wildcard
availability query. The indexed per-server query found the synthetic host
after propagation, and scoped claim/reply/asset/cleanup validation passed.
The mobile settings view now checks its selected exact synchronized profile
first, refreshes on profile change or manual refresh, and checks other badges
less frequently. A verified successful response (not a queued submission)
establishes Bridged mode; pending/failed transport cannot claim success.
The bridge status row uses a compact horizontal layout, and the availability
window allows small clock skew while rejecting stale or far-future heartbeats.


### Build 108: browse-first Bridge

- Normal configured transport remains preferred. Following a proven network
  outage, recent browse results are served instantly and refreshed in a
  deduplicated background task. The original route is retried periodically.
  The bounded per-coordinator in-memory cache holds at most 64 entries / 8 MiB,
  refreshes after 15 seconds, and refuses entries older than five minutes.
  It is not a persistent offline database; restarting the app can require a
  new CloudKit read. Control/health/edit preflight and write requests stay live.
- Mac warms five default list calls (light Chats roster, groups, Tasks, Todos,
  Wiki index) about every 30 seconds. An authenticated encrypted snapshot is
  replaced in the existing per-host/server heartbeat, not appended to the
  request queue. Maximum raw payload 300 KiB, with per-entry timestamps and a
  75-second acceptance window. It is bound to the exact route, host and
  keyed credential proof. Any missing/oversized snapshot falls back to the
  normal typed request. No new CloudKit production schema is required.
- Queue polling runs every four seconds; health/warm publication is separately
  throttled. The client coalesces host discovery, avoids per-row background
  preview requests while bridged, and acknowledges successful browse results
  asynchronously. Explicit history/preview remains available.
- Account/profile credential change, fallback disable, auth/TLS rejection, or
  a write invalidates the local read cache; pre-write warm snapshots cannot
  serve a post-write refresh. Pending/uncertain write reconciliation is unchanged.
  Mac clearing completed data also removes the warm snapshot; scheduled sync
  can refill it. Original server data remains untouched.


### Build 109: high-frequency active-session feed

- The Mac samples active/replying sessions in its independent four-second
  scheduler (up to three sessions per route, two routes concurrently).
  Latest-history requests create a short-lived viewing hint; the most recently
  viewed session gets priority and other active sessions rotate fairly.
  Existing normal queue jobs and background roster sync are not blocked.
- Each sample gets authorized display state and the latest canonical history
  page (50 events). Locked or failed sessions are excluded. An encrypted
  per-route active record is replaced in place, with a 25-second freshness
  window. Unchanged data is refreshed at most every 16 seconds rather than
  rewritten on every poll. The record uses the existing acknowledged-read
  retention, is cleared on Bridge disable/cache clear, and cannot be claimed.
- The mobile reads that exact record and coalesces its fetch for state and
  history; active display cache refreshes after five seconds, and chat polls
  every six seconds. A mobile viewing hint is renewed at most every two
  minutes using an ordinary latest-history read. Unavailable/oversized/stale
  data falls back to existing typed read requests.
- Presentation-only session state has a distinct local cache key; actual
  session control, explicit resume, authorization, and writes still use
  verified live state. Historical paging remains on-demand. No SSE/Terminal
  emulation and no backend API or schema changes.
