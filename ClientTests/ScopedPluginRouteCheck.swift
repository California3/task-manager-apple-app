import Foundation
@main struct RouteCheck {
    static func main() {
        let base = URL(string:"http://example.invalid:7729/api/proxy/abc/7729")!
        let r = ScopedPluginRoute(base: base,title:"Notebook",pluginID:"notebook")!
        precondition(r.upstream(r.entry,method:"GET")?.absoluteString == base.absoluteString + "/plugins/notebook/")
        precondition(r.nativeDestination == .notebook(noteID:nil))
        let nativeNote = ScopedPluginRoute.recognize(URL(string:"http://localhost:7729/plugins/notebook/#note=note%20id")!, base:base)!
        precondition(nativeNote.nativeDestination == .notebook(noteID:"note id"))
        let sentinel = ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/sentinel-probe")!,base:base)!
        precondition(sentinel.nativeDestination == .sentinelProbe(probeID:nil))
        precondition(ScopedPluginRoute.recognize(URL(string:"http://127.0.0.1:7729/plugins/sentinel-probe/")!,base:base)?.nativeDestination == .sentinelProbe(probeID:nil))
        precondition(ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/notebook/assets/sample/fixture.png")!,base:base)?.nativeDestination == nil)
        precondition(ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/notebook/api/notes")!,base:base)?.nativeDestination == nil)
        precondition(ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/notebook-other/")!,base:base)?.nativeDestination == nil)
        precondition(ScopedPluginRoute.recognize(URL(string:"https://unrelated.invalid/plugins/notebook/")!,base:base) == nil)
        let invalidNote = ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/notebook/#note=..%2Fsecret")!,base:base)!
        precondition(invalidNote.nativeDestination == .notebook(noteID:nil))
        let event = try! JSONDecoder().decode(WorkspaceNotification.self,from: Data(#"{"id":1,"ts":0,"event":"probe-abnormal","heading":"Probe fixture","link":"http://localhost:7729/plugins/sentinel-probe/"}"#.utf8))
        guard case .web(let eventURL) = event.destination(base:base) else { fatalError("Expected plugin link destination") }
        precondition(ScopedPluginRoute.recognize(eventURL,base:base)?.nativeDestination == .sentinelProbe(probeID:nil))

        func local(_ path: String)->URL { URL(string:path,relativeTo:r.entry)!.absoluteURL }
        precondition(r.upstream(local("/plugins/notebook/api/upload"),method:"POST")?.absoluteString == base.absoluteString + "/plugins/notebook/api/upload")
        precondition(r.upstream(local("/plugins/tables/api"),method:"GET") == nil)
        let cross = local("/plugins/sentinel-probe/")
        precondition(r.upstream(cross,method:"GET") == nil)
        precondition(r.nativeLinkedURL(cross)?.absoluteString == base.absoluteString + "/plugins/sentinel-probe/")
        precondition(r.nativeLinkedURL(local("/plugins/unknown/")) == nil)
        precondition(r.nativeLinkedURL(local("/plugins/sentinel-probe/api/probes")) == nil)

        precondition(r.upstream(local("/api/settings"),method:"POST") == nil)
        precondition(r.upstream(local("/plugins/notebook/%2fapi"),method:"GET") == nil)
        precondition(r.upstream(local("/plugins/notebook/%252e%252e"),method:"GET") == nil)
        precondition(r.upstream(local("/static/lib.js"),method:"POST") == nil)
        precondition(r.upstream(local("/static/lib.js"),method:"GET") != nil)
        let report = ScopedPluginRoute(base:base,title:"Reports",builtinURL:"./reports")!
        precondition(report.entry.path.hasSuffix("/reports"))
        precondition(report.entry.absoluteString.hasSuffix("/reports/"))
        precondition(report.upstream(URL(string:"/api/reports/settings",relativeTo:report.entry)!.absoluteURL,method:"PUT") != nil)
        precondition(report.upstream(URL(string:"/api/settings",relativeTo:report.entry)!.absoluteURL,method:"PUT") == nil)
        let recognized = ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/notebook/path?a=1")!,base:base)!
        precondition(recognized.upstream(recognized.entry,method:"GET")?.absoluteString == base.absoluteString+"/plugins/notebook/path?a=1")
        precondition(ScopedPluginRoute.recognize(URL(string:"http://example.invalid:7729/plugins/notebook/")!,base:base) == nil)
        precondition(ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/api/settings")!,base:base) == nil)
        let localURL = URL(string:"http://127.0.0.1:7729/plugins/notebook/path?a=%2B#note")!
        let loop = ScopedPluginRoute.recognize(localURL, base:base)!
        precondition(loop.entry.fragment == "note")
        precondition(loop.upstream(loop.entry,method:"GET")?.absoluteString == base.absoluteString + "/plugins/notebook/path?a=%2B")
        let scoped = r.localLoopbackLink(localURL)!
        precondition(scoped.host == r.entry.host && scoped.fragment == "note")
        precondition(r.upstream(scoped, method:"GET")?.absoluteString == base.absoluteString + "/plugins/notebook/path?a=%2B")
        precondition(r.localLoopbackLink(URL(string:"http://localhost:7729/plugins/other/")!) == nil)
        precondition(!r.isExternal(localURL))
        precondition(ScopedPluginRoute.recognize(URL(string:"http://127.0.0.1:7729/api/settings")!,base:base) == nil)
        let pi = ScopedPluginRoute(base:base,title:"Pi",pluginID:"pi-runner")!
        func piURL(_ path: String) -> URL { URL(string: path, relativeTo: pi.entry)!.absoluteURL }
        precondition(pi.supportsAdminAuthentication && pi.allowsSettingsToken(piURL("api/config"), method: "GET"))
        precondition(pi.allowsSettingsToken(piURL("api/providers/fetch-models"), method: "POST"))
        precondition(!pi.allowsSettingsToken(piURL("api/status"), method: "GET"))
        precondition(!pi.allowsSettingsToken(piURL("/api/settings"), method: "GET"))
        precondition(!r.supportsAdminAuthentication && !r.allowsSettingsToken(local("api/config"),method:"PUT"))
        let gateway = ScopedPluginRoute(base:base,title:"AI Gateway",pluginID:"ai-gateway")!
        precondition(gateway.allowsSettingsToken(URL(string:"api/admin/providers",relativeTo:gateway.entry)!.absoluteURL,method:"GET"))
        precondition(!gateway.allowsSettingsToken(URL(string:"api/admin/bootstrap",relativeTo:gateway.entry)!.absoluteURL,method:"GET"))
        let newAPI = ScopedPluginRoute(base:base,title:"New API",pluginID:"new-api")!
        precondition(newAPI.nativeDestination == .newAPI)
        precondition(ScopedPluginRoute.recognize(URL(string:"http://localhost:7729/plugins/new-api/")!,base:base)?.nativeDestination == .newAPI)
        precondition(ScopedPluginRoute.recognize(URL(string:base.absoluteString+"/plugins/new-api/api/admin/tokens")!,base:base)?.nativeDestination == nil)
        precondition(ScopedPluginRoute.recognize(URL(string:"https://unrelated.invalid/plugins/new-api/")!,base:base) == nil)
        precondition(newAPI.allowsSettingsToken(URL(string:"api/admin/bootstrap",relativeTo:newAPI.entry)!.absoluteURL,method:"GET"))
        let codex = ScopedPluginRoute(base:base,title:"Codex CLI",pluginID:"codex-cli-runner")!
        precondition(codex.needsNativeTokenWithoutMarker(URL(string:"api/config",relativeTo:codex.entry)!.absoluteURL,method:"GET"))
        let setup = ScopedPluginRoute(base:base,title:"Easy Setup",builtinURL:"./easy-setup")!
        precondition(setup.allowsSettingsToken(URL(string:"/api/settings/claude",relativeTo:setup.entry)!.absoluteURL,method:"PUT"))
        precondition(!setup.allowsSettingsToken(URL(string:"/api/settings/unlock",relativeTo:setup.entry)!.absoluteURL,method:"POST"))
        print("Scoped plugin route checks passed")
    }
}
