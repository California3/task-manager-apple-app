import Foundation

@main
struct ControlRoundTrip {
    enum TestFailure: Error { case mismatch(String) }

    static func require(_ condition: Bool, _ description: String) throws {
        guard condition else { throw TestFailure.mismatch(description) }
    }

    @MainActor static func main() async throws {
        let root = try TaskManagerAPI.serverURL("https://127.0.0.1:18443")
        let red = TaskManagerAPI(baseURL: root.appendingPathComponent("red"), token: "simulator-only")
        let blue = TaskManagerAPI(baseURL: root.appendingPathComponent("blue"), token: "simulator-blue")
        try await red.checkConnection()
        try await blue.checkConnection()
        // /bounce answers every GET with 302. The client must surface the status
        // instead of following so the Authorization header never leaves the typed origin.
        let bounce = TaskManagerAPI(baseURL: root.appendingPathComponent("bounce"), token: "simulator-only")
        do {
            try await bounce.checkConnection()
            throw TestFailure.mismatch("redirect was followed")
        } catch TaskManagerAPI.Failure.http(let status) {
            try require((300..<400).contains(status), "bounce status \(status)")
        }
        try require(TaskManagerAPI.Failure.http(302).errorDescription?.contains("Redirects are not followed") == true,
                    "redirect surface explains no-follow")
        print("PASS redirect surface: 302 raised instead of followed")
        let sid = "sample"
        func trigger(_ text: String) throws -> SlashTrigger {
            guard let match = SlashTrigger(text, selection: NSRange(location: text.utf16.count, length: 0)) else {
                throw TestFailure.mismatch("missing slash match")
            }
            return match
        }
        let commands = try await red.runnerCommands(in: sid)
        let redDescriptor = try await red.controls(for: "sdk")
        try require(redDescriptor.supports("server_info"), "runner commands capability")
        let lookup = try trigger("/pee")
        let opts = SlashOption.options(lookup, commands: commands, skills: try await red.skills(matching: lookup.query),
                                       prefix: redDescriptor.metadata?.skillCommandPrefix, runner: "sdk")
        try require(opts.map(\.id) == ["/peek"], "runner alias")
        try require(lookup.inserting(opts[0].token, in: "/pee")?.text == "/peek ", "selection inserts only")
        for invalid in ["https://site.invalid/path", "look/file", "/skill argument", "folder/a/b", "x/@y"] {
            try require(SlashTrigger(invalid, selection: NSRange(location: invalid.utf16.count, length: 0)) == nil, "bad trigger")
        }
        let middle = "🍎 notes /rev then continue"
        let caret = "🍎 notes /rev".utf16.count
        guard let partial = SlashTrigger(middle, selection: NSRange(location: caret, length: 0)) else {
            throw TestFailure.mismatch("Unicode caret")
        }
        let skills = try await red.skills(matching: partial.query)
        let matches = SlashOption.options(partial, commands: commands, skills: skills, prefix: nil, runner: "sdk")
        try require(matches.map(\.id) == ["/review-notes"], "mid-message skills")
        try require(partial.inserting(matches[0].token, in: middle)?.text.hasSuffix("then continue") == true, "preserve suffix")
        let bluePrefix = try await blue.controls(for: "sdk").metadata?.skillCommandPrefix
        let blueOptions = SlashOption.options(try trigger("/"), commands: [], skills: try await blue.skills(matching: ""),
                                               prefix: bluePrefix, runner: "sdk")
        try require(blueOptions.map(\.token) == ["$blue-notes"], "backend skill prefix and isolation")
        let invocation = blueOptions[0].token + " sample argument"
        try await blue.send(invocation, to: sid)
        try require(try await blue.history(sid).messages.contains { $0.role == "user" && $0.text == invocation },
                    "skill plus arguments use normal message route")
        print("PASS scoped skills, command aliases, Unicode cursor, literal invocation with arguments")
        let reading = try await red.history("reading")
        let garden = try await red.history("garden")
        try require(reading.messages.count == 40 && reading.messages[19].uuid == "read-20", "stable reading checkpoint")
        try require(garden.messages.map(\.id) == ["garden-intro"], "distinct second conversation")
        print("PASS independent landscape fixture transcripts and stable reading checkpoint")
        let workers = try await red.subagents(sid)
        try require(workers.count == 1 && workers[0].finalSummary == "Two notes reviewed", "filter worker parent")
        try require(try await blue.subagents(sid).first?.title == "Blue worker", "worker backend scope")
        let jobs = try await red.backgroundTasks(sid)
        guard jobs.count == 1, let job = jobs.first else { throw TestFailure.mismatch("background filtering") }
        try require(job.id.value == "job-sample", "background identity")
        try require(try await red.backgroundDetail(job.id, session: sid).progress == 40, "background progress")
        try require(try await red.logs(job.id).first?.content == "Indexed two notes", "linked job logs")
        do {
            _ = try await red.backgroundDetail(job.id, session: "working")
            throw TestFailure.mismatch("foreign background detail")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        let native = try await red.nativeTasks(sid)
        try require(native.first?.hasOutput == true && native.first?.usage?.toolUses == 3, "native task metadata")
        let output = try await red.taskOutput("note-check", session: sid)
        try require(output.truncated && output.content == "Both links resolved.", "linked output with truncation")
        try require(try await red.nativeTasks("working").isEmpty, "other session native tasks")
        do {
            _ = try await red.taskOutput("mismatch", session: sid)
            throw TestFailure.mismatch("foreign task output")
        } catch TaskManagerAPI.Failure.invalidResponse {}
        print("PASS session activity over HTTPS: worker scope, linked jobs and logs, native tasks and output identity")
        let pins = SessionPins()
        await pins.reload(red, session: sid)
        guard let archived = pins.items.first else { throw TestFailure.mismatch("archived pin") }
        var history = ConversationHistory()
        history.receiveLatest(try await red.history(sid))
        let pages = try await history.pagesToReveal(archived.id) { try await red.history(sid, before: $0) }
        try require(pages.count == 1, "older page requested")
        for (cursor, page) in pages { history.prepend(page, requested: cursor) }
        try require(history.turns.first?.uuid == archived.id, "pin located across pages")
        guard let current = history.turns.last else { throw TestFailure.mismatch("current turn") }
        await pins.save(current, api: red, session: sid)
        await pins.reload(red, session: sid)
        try require(pins.ids.contains(current.id), "server acknowledged pin")
        try require(try await blue.pins(sid).allSatisfy { $0.id != current.id }, "other instance pins")
        try require(try await red.pins("working").allSatisfy { $0.id != current.id }, "other session pins")
        let unauthenticated = TaskManagerAPI(baseURL: red.baseURL, token: "")
        await pins.remove(current.id, api: unauthenticated, session: sid)
        try require(pins.error != nil && pins.ids.contains(current.id), "failed delete preserves local pin")
        await pins.remove(current.id, api: red, session: sid)
        await pins.reload(red, session: sid)
        try require(pins.ids == [archived.id], "unpin preserves adjacent pin")
        do {
            _ = try await history.pagesToReveal("absent") { try await red.history(sid, before: $0) }
            throw TestFailure.mismatch("missing message")
        } catch PinLocationError.missing {}
        print("PASS pin, server readback, older-page reveal, missing turn, rejected removal and isolation")
        let state = try await red.sessionState(sid, runner: "sdk")
        let options = try await red.modelCatalog(for: state)
        let descriptor = try await red.controls(for: "sdk")
        try require(descriptor.supports("model_set") && options.supports1M == true, "supported model controls")
        guard let harbor = options.choices.first(where: { $0.model == "harbor" }) else {
            throw TestFailure.mismatch("missing model")
        }
        var choice = SessionModelChoice(harbor.model)
        choice.extended = true
        try await red.changeModel(to: choice.value, from: state)
        let extended = try await red.sessionState(sid, runner: "sdk")
        try require(extended.model == "harbor[1m]", "live model and 1M persisted")
        try require(try await blue.sessionState(sid, runner: "sdk").model == "orbit", "other backend model")
        try require(try await red.sessionState("paused", runner: "sdk").model == "orbit", "other session model")
        let wrongAccount = TaskManagerAPI(baseURL: blue.baseURL, token: red.token)
        do {
            try await wrongAccount.changeModel(to: "", from: try await blue.sessionState(sid, runner: "sdk"))
            throw TestFailure.mismatch("foreign credential accepted")
        } catch TaskManagerAPI.Failure.http(403) {}
        try require(try await red.usage(sid).totals.cacheCreationInputTokens == 2, "cache breakdown")
        try require(try await red.context(sid)?.fractionUsed == 0.25, "initial context")
        try await red.compact(extended)
        try require(try await red.context(sid)?.fractionUsed == 0.05, "compacted context")
        try require(try await blue.context(sid)?.fractionUsed == 0.25, "other backend context")
        let working = try await red.sessionState("working", runner: "sdk")
        do { try await red.compact(working); throw TestFailure.mismatch("busy compact") }
        catch SessionControlError.busy {}
        choice.extended = false
        try await red.changeModel(to: choice.value, from: extended)
        let standard = try await red.sessionState(sid, runner: "sdk")
        try require(standard.model == "harbor", "restore standard context")
        try await red.changeModel(to: "", from: standard)
        try require(try await red.sessionState(sid, runner: "sdk").model == "", "runner default")
        let paused = try await blue.sessionState("paused", runner: "sdk")
        try await blue.changeModel(to: harbor.model, from: paused)
        let saved = try await blue.sessionState("paused", runner: "sdk")
        try require(saved.model == harbor.model && !saved.running, "saved for next resume")
        let codex = try await red.sessionState("paused-codex", runner: "codex")
        let codexOptions = try await red.modelCatalog(for: codex)
        try require(codexOptions.supports1M == false, "runner-specific 1M capability")
        try await red.changeModel(to: harbor.model, from: codex)
        let savedCodex = try await red.sessionState("paused-codex", runner: "codex")
        try require(savedCodex.model == harbor.model && !savedCodex.running, "stopped Codex model")
        try await red.interrupt("working", runner: "sdk")
        try require(try await red.sessionState("working", runner: "sdk").replying == false, "stop current reply")
        try require(try await blue.sessionState("working", runner: "sdk").replying, "other profile still busy")
        let bytes = Data("two synthetic notes".utf8)
        let reference = try await red.upload(bytes, filename: "notes.txt", in: sid)
        let edit = ChatAttachment.insert(reference, in: "🍎 read", selection: NSRange(location: 7, length: 0))
        try require(edit.0 == "🍎 read `./uploads/test-notes.txt` ", "insert server reference")
        try require(edit.1.location == edit.0.utf16.count, "attachment caret")
        do { _ = try ChatAttachment.reference("../other"); throw TestFailure.mismatch("escaped upload path") }
        catch ChatAttachment.Failure.invalidReference {}
        do { _ = try await wrongAccount.upload(bytes, filename: "notes.txt", in: sid); throw TestFailure.mismatch("foreign upload token") }
        catch TaskManagerAPI.Failure.http(403) {}
        print("PASS authenticated multipart file, inserted reference, and scoped stop with busy state readback")
        print("PASS native client over verified HTTPS: models, 1M, usage, compact, busy state, profile credentials and session isolation")
    }
}
