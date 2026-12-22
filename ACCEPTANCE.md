# Device and API acceptance

Record the revision, Xcode build, SDK, simulator runtime, device or simulator model, and individual outcomes. Use a disposable, authorized backend for writes. Keep credentials, server addresses and chat contents out of test reports.

| Check | Procedure | Expected result |
| --- | --- | --- |
| Standard iPhone | On the narrow display, connect, open a session, type a multiline draft with the keyboard visible, rotate and send. | The intended session stays selected. Send remains reachable, the reply appears once, and the keyboard clears the composer. |
| Typed URL acceptance | In Settings type an `http://` address (IP or hostname) and an `https://` one. Connect to each. On the plaintext one note the warning. Send a message on both. Watch the request target. | Both schemes connect. The plaintext address shows only a non-blocking warning. HTTPS certificate chain and hostname are verified by the app (`SecTrustEvaluateWithError`) — not assumed from ATS, whose global relaxation is described below. No request or credential is sent to another origin and no HTTPS address is downgraded to HTTP. A server redirect (302) surfaces as an error instead of being followed. |
| Latency delivery | Against the synthetic latency fixtures, send in a session whose user echo is delayed and whose reply streams in deltas. Watch the transcript without leaving the conversation. | The user's own bubble appears immediately. Partial reply text appears in the same conversation while it streams. When the formal message lands, the preview retires and the transcript keeps exactly one row per turn. |
| Disconnect recovery | In the latency-drop fixture, send a message whose feed is cut mid-reply while history already holds the full turn. Wait for the automatic reconnect. | A reconnect notice appears without leaving the conversation. The missing reply is recovered from history and shows as one row. The stale preview and the notice both clear. |
| Failure retry | In the fail-once fixture, send twice. In the fail-always fixture, send and use Edit. | A failed send shows Not sent with Retry (and Edit). Retry delivers the message and collapses to one row. Edit returns the text to the composer and drops the failed row. |
| Duo hinge | In Device Hub select Closed. Open a session and scroll to an identifiable older turn. Type an unsent draft. Select Partially Open, Open, then Closed without reselecting the session. Record the outcome at each stop. | Session, navigation, reading position and draft survive each display handoff. Controls clear the camera and remain usable when bars become vertical. |
| Duo tabletop (portrait half-fold) | Start on the open inner display, rotate to portrait, then set the hinge to partially open so it runs horizontally. In a writable chat, inspect messages and open and dismiss the software keyboard. Return to flat, then repeat the side-by-side book check. | The history stays above the reserved division and the draft, Send and tools stay below it and clear of the keyboard. No control or message crosses the hinge. Rotation alone or the synthetic layout test does not establish native hinge detection. |
| Navigation | Create an SDK chat. Rename it, add a star, filter to starred and return. Open another session, then return. | The returned session ID stays selected after creation and rename. The star filter reflects the server response. |
| Backend isolation | On two disposable backends with the same session ID and different tokens, leave different drafts, switch back, and send. Try a rejected write. | Only the selected server receives its credential and turn. Switching back restores that server’s draft and selection. A denied write shows an error. |
| Paging and reconnect | Load multiple older pages and scroll away from the bottom. Interrupt the live connection while another client adds more than one page of turns. Reconnect. | The list keeps chronological order and the reading position. Missing turns are recovered, with one row per server UUID. |
| Pins and actions | Pin a message, inspect the pins, then unpin. On a disposable session, fork and inspect both histories. | Pin removal affects only the selected session. A fork opens its own ID. The source stays available. |
| Accessibility | With accessibility text sizes, VoiceOver, Reduce Transparency and both appearances, navigate through the list, messages, composer and error recovery. | Controls have intelligible labels. Text stays readable, can wrap, and remains reachable with the keyboard open. |
| Tasks and todos | In the demo open Build weekly report, inspect progress and logs, then create and complete a todo. Repeat the hinge sequence while composing a todo. | The selected task, its progress and logs, and the unfinished todo survive each transition. |

Run `scripts/check-iphone.sh` on a Mac with Xcode 27.1 selected. The script builds the iOS 18+ app against SDK 27.1 and runs the native flow on an iPhone 17 (runtime 27.0) and iPhone Duo (runtime 27.1), plus iPad Pro 11-inch (M5) on runtime 27.0. The landscape batch below selects five cases; the full suite also covers tasks, session controls and activity. It creates disposable simulators, installs a short-lived test CA in each, and starts a loopback-only HTTPS peer. The chat test enters the address and synthetic credential in Settings, opens a session, sends from the keyboard and checks the streamed reply. The suite also exercises session controls and demo task/todo rotation. Set `APPLE_CHECK_RESULTS` to a fresh directory to retain the per-device xcresults and simulator capability inventory. The manual workflow preserves these for three days.

## Next simulator batch

Run the UI cases below on iPhone 17 (iOS 27.0) and iPhone Duo (iOS 27.1) with Xcode and SDK 27.1. The release device build is unsigned. The simulator tests use local signing so the app can access its Keychain.

| XCTest | Evidence to collect per simulator |
| --- | --- |
| `testConnectAndChatOverHTTPS` | Connect through Settings, verify a streamed reply, terminate and relaunch, then send successfully with the restored profile and token. |
| `testSendShowsImmediateEchoAndKeepsExactlyOneRow` | Send against the delayed-echo fixture. Capture the optimistic bubble before the server echo, then confirm the canonical turn replaces it in place and the reply lands as one row per side. |
| `testStreamPreviewAppearsAndRetiresOnFormalReply` | Capture the streaming preview bubble mid-delta, then confirm it is gone once the formal assistant message is on screen. |
| `testFailedSendOffersRetryUntilItLands` | Fail the first POST. Capture the Not sent bubble, tap Retry, and confirm the send lands as one row with the Retry affordance gone. |
| `testFailedSendOffersEditToRecoverText` | Fail every POST. Tap Edit and confirm the text returns to the composer and the failed row is dropped. |
| `testDroppedStreamReconnectsAndCatchesUp` | Cut the SSE feed mid-reply. Capture the partial preview and the reconnect notice, then confirm catch-up brings the reply as one row and both transient surfaces clear. |
| `testModelUsageAndCompactPreserveDraft` | Open Session information with a draft, choose Harbor and 1M, read back the model, then compact. The synthetic peer's reported context falls from 25% to 5% and the draft survives. |
| `testControlActionsDisabledDuringReply` | Open a busy session. Model selection, the context toggle and compact are disabled. |
| `testComposerCompletesSkillBeforeExplicitSend` | Inspect the suggestion list, select a skill, add arguments and send. On iPad, also verify landscape sidebar selection and accept with Tab. Save the native screenshots from both steps. |
| `testStopReplyKeepsDraft` | Stop a busy reply and verify the unsent text survives while the send action becomes available again. |
| `testInspectSessionActivity` | From a conversation, inspect a completed subagent, a linked background job and its logs, and a native task with truncated output. |
| `testPinAndRevealOlderMessage` | Pin a turn, revisit an archived pin beyond the loaded page, unpin it from the transcript and verify the other pin remains. |
| `testSelectedTaskLogsSurviveRotation` | The selected task log survives rotation. |
| `testCreateAndCompleteTodo` | A todo draft survives rotation and the todo can be completed. |

The HTTPS peer uses synthetic values. A compact acknowledgment means the request was accepted. Window size and percentage come from a separate server reading. Record physical hinge transitions independently in Device Hub.

A rotation test covers orientation only. Use Device Hub’s actual three hinge controls for fold acceptance. Check iPad multiwindow, split-screen and keyboard navigation independently. A macOS build needs its own target and window/keyboard acceptance.

For API compatibility, compare the native client's route, verb, payload, response fields, pagination cursor and authentication behavior to the supported backend version. Add independent client tests using synthetic values and run them before checking a disposable deployment. Maintain independent outcomes for mocked client requests, live backend integration and device UI checks.

[Apple Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines) · [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass) · [Duo adaptation](https://developer.apple.com/iphone-duo/prepare/) · [Device Hub controls](https://developer.apple.com/documentation/xcode/interacting-with-your-app-in-device-hub)

## Transport policy (ATS isolation)

The app ships **no App Transport Security relaxation**. `AppInfo.plist` contains only `NSAllowsLocalNetworking` (loopback/link-local, so local fixtures work; it does not permit arbitrary hosts). The two schemes take separate transports:

| Scheme | Transport | Trust / ATS status |
| --- | --- | --- |
| `https://` | URLSession | Full system ATS policy in force. The app adds explicit `SecTrustEvaluateWithError` (chain + hostname) on every server-trust challenge, cancels non-trust challenges, refuses redirects (3xx surfaces as `Failure.http`), and scopes the credential to the typed origin (`sameOrigin` in `makeRequest`). Do **not** describe this as "ATS equivalence" — ATS stays untouched and the app layers extra checks on top. |
| `http://` | `PlainTextTransport` — raw-TCP HTTP/1.1 over Network.framework | Deliberately **no** transport security (the Settings screen warns before connecting). No redirects are followed; the credential only ever goes to the typed origin; `Connection: close` per request. ATS never applies because URLSession is not involved — which is why no relaxation key is needed. |

Residual honesty requirements for release notes:
- The plaintext engine is hand-rolled HTTP/1.1: `Content-Length` and chunked bodies are supported, but there is no compression, connection reuse, or HTTP/2. A server that responds with something the engine cannot parse surfaces `Failure.malformed` rather than being silently retried. Every connect/send/receive is bounded by a timeout; EOF before a complete body surfaces `Failure.incompleteBody` instead of a partial result. The wire target comes from `makeRequest` (URLComponents), so the typed path prefix is preserved — verified in `ClientTests/test_plain_wire.py` against a server mounted under `/work`.
- Streaming responses are de-framed per HTTP before line splitting, and lines are decoded as complete UTF-8 byte lines: a multibyte character split across TCP segments is reassembled and chunk framing never leaks into the SSE payload (`test_plain_wire.py` serves chunked SSE with 7-byte chunks that cut mid-character).
- Recording a local-loopback `http://` acceptance under `NSAllowsLocalNetworking` does **not** validate an arbitrary runtime host or a real LAN deployment — those need their own device acceptance with the raw-TCP path.
- HTTPS trust evaluation is app-enforced in addition to ATS, not a replacement for it.

## Session activity coverage

The activity screen reads a snapshot on entry and on refresh. The subagent list includes up to 80 recent workers. The background list selects jobs linked to this session from the first 500 unarchived background jobs returned by the server. The task index supplies no per-session cursor. Native tasks require a runner advertising task support. Captured output is requested only for a task with recorded output.

Device acceptance still needs VoiceOver traversal of all three sections, large text, a backend change with matching session IDs, and a Duo posture change while reading a task. Worker commands, transfers of control, native task interruption, live activity updates and workspace-wide pin browsing remain separate from this release.

## Chat layout and screenshot evidence

The simulator script records the model, device type, runtime and UDID beside each result bundle. The chat and slash-picker XCTest attachments retain original screenshots. The same synthetic conversation runs on all three models. The iPad case also captures the sidebar and detail together. Record the tested commit and attachment name when exporting each image.

| Device state | Checks and evidence |
| --- | --- |
| Standard iPhone | Check user and assistant bubbles, the multiline editor, the skill picker and the keyboard at normal and accessibility text sizes. Scroll away from the newest message during a reply. |
| Duo outer, partially open and flat inner display | Use Device Hub's fold and angle controls. Record the selected device and each indicated pose beside its native screenshot. Keep a selected chat, an unsent draft and an older visible turn through each transition. Inspect both sides of the input bar, native tab/sidebar controls and the system-reserved region. |
| iPad | Capture the regular-width sidebar, chat, keyboard suggestions and the same conversation in a narrower multitasking window. Verify the selected session, draft and visible turn survive resizing. |
| Input | Try touch, Tab, arrow keys, Return, Escape, marked text from an input method and VoiceOver. Choose an attachment from Files, inspect its reference and send separately. Test both appearances and Reduce Motion. |

A Duo simulator destination establishes the device model only. The previous runner's simctl and simctl io help exposed no hinge or pose command. Attach separate Device Hub evidence before labeling a capture as an inner or outer display. A rotation changes orientation only. Keep unverified poses out of the comparison page.

The composer supports backend-advertised commands that use ordinary chat messages, skill spelling from runner metadata, profile-specific skill lookup, confirmed model and compact controls in session information, file references, and stopping a supported reply. Desktop controls for mode changes, context clearing, emulated goals, queue editing, workspace browsing and mentions are separate features. Browser window capture is platform-specific.

## Landscape batch

The manual workflow defaults to the landscape suite. iPhone 17 exercises Settings, Keychain and a normal relaunch. Other chat checks launch a debug simulator against a unique synthetic loopback instance without writing a profile. iPad starts in landscape, captures both conversation histories and verifies two independent drafts and the screen position of a middle transcript turn. Touch and Tab each exercise skill selection and explicit send in a fresh instance. A failed UI assertion retains the app hierarchy and an original screenshot. Duo runs a chat control on its own simulator; an inner-display result requires a separate recorded hinge state.


### December 12 simulator results

[Run 4](https://github.com/California3/task-manager-apple-app/actions/runs/49015966118) tested `1ef6e95` on the standard Xcode 27 image. Xcode 27.1 (27A9275), the device and simulator SDKs at 27.1, and the Release device build were verified.

| Device | Observed outcome |
| --- | --- |
| iPad Pro 11-inch (M5), 27.0, landscape | The sidebar switched between two distinct histories. Both drafts survived the round trip, and the middle reading marker returned within the asserted tolerance of one bubble. Touch and Tab both displayed a skill suggestion. The editor still held the search prefix after selection in each case. Explicit send was not reached. |
| iPhone Duo, 27.1 | Touch displayed the skill suggestion, but the editor still held the search prefix after selection. The runner recorded no hinge state. |
| iPhone 17, 27.0 | The Settings connection opened the chat. The recording shows a delayed system Save Password prompt before the first message could be typed. Relaunch and the second reply were not reached. |

The next device run should verify completed skill insertion, parameter entry and a streamed reply on both input paths, plus login, first send and send after relaunch on iPhone. The screen-level screenshot capture also needs verification in landscape. Full-frame iPad video remains available for comparison at 19 and 25 seconds in the Tab case of run 4.
