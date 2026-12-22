import Foundation
@main struct RouteCheck {
    static func main() {
        let base = URL(string:"http://example.invalid:7729/api/proxy/abc/7729")!
        let r = ScopedPluginRoute(base: base,title:"Notebook",pluginID:"notebook")!
        precondition(r.upstream(r.entry,method:"GET")?.absoluteString == base.absoluteString + "/plugins/notebook/")
        func local(_ path: String)->URL { URL(string:path,relativeTo:r.entry)!.absoluteURL }
        precondition(r.upstream(local("/plugins/notebook/api/upload"),method:"POST")?.absoluteString == base.absoluteString + "/plugins/notebook/api/upload")
        precondition(r.upstream(local("/plugins/tables/api"),method:"GET") == nil)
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
        print("Scoped plugin route checks passed")
    }
}
