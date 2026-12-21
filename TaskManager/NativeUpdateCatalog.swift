import Foundation

struct NativeUpdateSkills: Decodable, Equatable {
    let bundleAvailable: Bool?
    let home: String?
    let skills: [NativeUpdateSkill]
}
struct NativeUpdateSkill: Decodable, Equatable {
    let name: String
    let blurb: String?
    let path: String?
    let bundled: Bool?
    let installed: Bool?
    let needsUpdate: Bool?
    let upToDate: Bool?

    func contentID(home: String?) -> String? {
        let root = home?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let folder = path?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let relative = !root.isEmpty && folder.hasPrefix(root + "/") ? String(folder.dropFirst(root.count + 1)) : name
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard installed == true, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\\") && !$0.contains("%") }) else { return nil }
        return "skills/" + relative + "/SKILL.md"
    }
}
struct NativeUpdateJob: Decodable, Equatable {
    let status: String?
    let kind: String?
    let phase: String?
    let message: String?
    let error: String?
    let progressPct: Double?
    var isRunning: Bool { status == "running" }
}
struct NativeUpdatePlugins: Decodable, Equatable {
    let platform: String?
    let stageEnabled: Bool?
    let plugins: [String: NativeUpdatePlugin]
}
struct NativeUpdatePlugin: Decodable, Equatable {
    struct Metadata: Decodable, Equatable {
        let label: String?
        let blurb: String?
    }
    let meta: Metadata?
    let localVersion: String?
    let remoteVersion: String?
    let execAbs: String?
    let stageError: String?
    let installed: Bool?
    let hasUpdate: Bool?
    let updateReady: Bool?
    let stagedReady: Bool?
    let install: NativeUpdateJob?
    var isStaged: Bool { updateReady == true || stagedReady == true }
    func awaitingStage(stageEnabled: Bool) -> Bool {
        stageEnabled && stageError?.isEmpty != false && !isStaged && (installed != true || hasUpdate == true)
    }
}
struct NativeUpdateRuntimes: Decodable, Equatable {
    let platform: String?
    let runtimesPackaged: Bool?
    let runtimes: [String: NativeUpdateRuntime]
}
struct NativeUpdateRuntime: Decodable, Equatable {
    let source: String?
    let path: String?
    let version: String?
    let localVersion: String?
    let remoteVersion: String?
    let onPath: Bool?
    let installUrl: String?
    let install: NativeUpdateJob?
    var officialInstallURL: URL? {
        guard let installUrl, let url = URLComponents(string: installUrl), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url.url
    }
}
struct NativeUpdateClients: Decodable, Equatable { let clients: [NativeUpdateClient] }
struct NativeUpdateClient: Decodable, Equatable {
    let ip: String?
    let port: Int?
    let version: String?
    let active: Bool?
    var address: String {
        let host = ip ?? "?"
        guard let port else { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
extension NativeUpdateRuntimes {
    func preservingRemote(from previous: Self?) -> Self {
        guard let previous else { return self }
        var merged = runtimes
        for (name, cached) in previous.runtimes {
            if let current = merged[name] {
                merged[name] = NativeUpdateRuntime(source: current.source, path: current.path, version: current.version,
                    localVersion: current.localVersion, remoteVersion: current.remoteVersion ?? cached.remoteVersion,
                    onPath: current.onPath, installUrl: current.installUrl ?? cached.installUrl, install: current.install)
            } else if cached.source == nil && cached.install?.isRunning != true {
                merged[name] = cached
            }
        }
        return Self(platform: platform ?? previous.platform, runtimesPackaged: runtimesPackaged ?? previous.runtimesPackaged,
                    runtimes: merged)
    }
}

extension NativeUpdatePlugins {
    func preservingRemote(from previous: Self?) -> Self {
        guard let previous else { return self }
        var merged = plugins
        for (name, cached) in previous.plugins {
            if let local = merged[name] {
                let remote = local.remoteVersion ?? cached.remoteVersion
                let needsUpdate = local.installed == true && local.localVersion != nil &&
                    remote != nil && local.localVersion != remote
                merged[name] = NativeUpdatePlugin(meta: local.meta ?? cached.meta, localVersion: local.localVersion,
                    remoteVersion: remote, execAbs: local.execAbs, stageError: local.stageError, installed: local.installed,
                    hasUpdate: local.hasUpdate == true || needsUpdate, updateReady: local.updateReady,
                    stagedReady: local.stagedReady, install: local.install)
            } else if cached.installed != true && cached.install?.isRunning != true {
                merged[name] = cached
            }
        }
        return Self(platform: platform ?? previous.platform, stageEnabled: stageEnabled ?? previous.stageEnabled,
                    plugins: merged)
    }
}

extension TaskManagerAPI {
    func nativeUpdateSkills() async throws -> NativeUpdateSkills {
        try await request(["api", "skills", "dist"])
    }
    func nativeUpdatePlugins(remote: Bool) async throws -> NativeUpdatePlugins {
        try await request(["api", "plugins-dist", "status"], query: [URLQueryItem(name: "remote", value: remote ? "1" : "0")])
    }
    func nativeUpdateRuntimes(remote: Bool) async throws -> NativeUpdateRuntimes {
        try await request(["api", "runtimes", "status"], query: [URLQueryItem(name: "remote", value: remote ? "1" : "0")])
    }
    func nativeUpdateClients() async throws -> NativeUpdateClients {
        try await request(["api", "update", "clients"])
    }
    func installNativeUpdateSkill(_ name: String) async throws {
        try validateUpdateDistributionID(name)
        struct Body: Encodable { let name: String }
        struct Receipt: Decodable { let installed: Int?; let ok: Bool? }
        let receipt: Receipt = try await request(["api", "skills", "dist", "install"], method: "POST",
            body: JSONEncoder().encode(Body(name: name)), contentType: "application/json")
        guard receipt.ok != false, receipt.ok == true || receipt.installed != nil else { throw Failure.invalidResponse }
    }
    func refreshNativeUpdatePlugin(_ id: String) async throws {
        try await refreshUpdateDistribution("plugins-dist", id: id)
    }
    func refreshNativeUpdateRuntime(_ name: String) async throws {
        try await refreshUpdateDistribution("runtimes", id: name)
    }
    private func refreshUpdateDistribution(_ scope: String, id: String) async throws {
        try validateUpdateDistributionID(id)
        struct Receipt: Decodable { let ok: Bool }
        let result: Receipt = try await request(["api", scope, id, "refresh"],
            query: [URLQueryItem(name: "force", value: "1"), URLQueryItem(name: "background", value: "1")],
            method: "POST")
        guard result.ok else { throw Failure.invalidResponse }
    }
    private func validateUpdateDistributionID(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\\"), !id.contains("%"),
              id.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalidURL }
    }
}
