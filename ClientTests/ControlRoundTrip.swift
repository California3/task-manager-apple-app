import Foundation

@main
struct ControlRoundTrip {
    enum TestFailure: Error { case mismatch(String) }

    static func require(_ condition: Bool, _ description: String) throws {
        guard condition else { throw TestFailure.mismatch(description) }
    }

    static func main() async throws {
        let root = try TaskManagerAPI.serverURL("https://127.0.0.1:18443")
        let red = TaskManagerAPI(baseURL: root.appendingPathComponent("red"), token: "simulator-only")
        let blue = TaskManagerAPI(baseURL: root.appendingPathComponent("blue"), token: "simulator-blue")
        try await red.checkConnection()
        try await blue.checkConnection()
        let sid = "sample"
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
        print("PASS native client over verified HTTPS: models, 1M, usage, compact, busy state, profile credentials and session isolation")
    }
}
