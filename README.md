# Task Manager Apple App

A native SwiftUI client for talking to agents on a Task Manager server. On iPhone, open **Chats** to choose a conversation, read earlier turns, send a message or create an SDK conversation. Long-press a session to rename or star it. The list menu filters starred sessions and switches servers. **Tasks** shows progress, recent logs and todos.

In a chat, open **Conversation actions → Session information** to choose a model, select a supported 1M context window, inspect token and cost breakdowns, or request compact. Controls follow the selected runner’s advertised capabilities.

Open `TaskManager.xcodeproj` on a Mac in Xcode 27.1 and select the **TaskManager** scheme. The build uses the iOS 27.1 SDK and supports deployment to iOS 18 or later. Use a reachable HTTPS backend such as `https://example.invalid` (replace this placeholder). Credentials are stored in Keychain per server. **Open Demo Workspace** opens an in-memory task and todo demo.

## Client checks

Run `scripts/check-client.sh` from a fresh checkout with Swift 6.2 or later on Linux or macOS. To choose a compiler set `SWIFTC` to its executable. The script parses the Apple source and compiles and executes the shared client tests. All test requests are intercepted in process. No server, secrets or third-party package installations are needed.

On Linux, `scripts/check-controls.sh` runs the Swift API client against two synthetic HTTPS profiles with overlapping session IDs. It uses Python 3, OpenSSL, curl and a private mount namespace (util-linux with unprivileged user namespaces and the Debian-style CA bundle path). Its short-lived CA is trusted only by that test process tree.

On a Mac with Xcode 27.1 selected, install compatible simulator runtimes for a standard iPhone 17 and iPhone Duo. Run `scripts/check-iphone.sh` to compile the unsigned device target and exercise the HTTPS chat, session controls and task/todo flows on both simulators. The optional GitHub Actions workflow runs only on explicit manual dispatch. It uses a standard GitHub macOS runner and requires Xcode 27.1 on that image. See [device acceptance](ACCEPTANCE.md) for the interactive checks.

## Install on your iPhone

Add your Apple Account under Xcode Settings, select your own team under **Signing & Capabilities**, connect and trust the phone, enable Developer Mode when prompted, and run the scheme on the phone. Keep the bundle ID `com.california3.taskmanager` and the same signing team for subsequent installations.

A free Personal Team provisioning profile expires after seven days. Run from Xcode again to reinstall with fresh provisioning. Paid program members can register their device, archive for a physical-device destination, export an Ad Hoc build in Organizer and install that signed IPA using Apple Configurator or Xcode. Check the expiration date of the actual profile and renew and reinstall before it expires. [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [Ad Hoc profiles](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile)

## Platform scope

The current project targets iPhone and iPad. iPad split-screen acceptance and a native macOS target are pending. The distribution app icon is pending. Chat supports text turns, SDK and Codex sends, paging, live updates, message pins, fork and usage inspection. Plugin-specific content, permission answers, attachments, per-session unlocking, and comprehensive runner controls remain open.
