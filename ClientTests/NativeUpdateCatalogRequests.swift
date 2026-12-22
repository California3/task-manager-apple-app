import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
private final class CatalogInterceptor: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let method = request.httpMethod
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let contentType = request.value(forHTTPHeaderField: "Content-Type")
        precondition(url.host == "fixture.invalid" && url.scheme == "https" && url.path.hasPrefix("/work/"))
        let data: String
        switch url.path.dropFirst("/work/".count) {
        case "api/skills/dist":
            data = #"{"bundle_available":true,"home":"/fixture","skills":[{"name":"good","path":"/fixture/category/good","installed":true}]}"#
        case "api/plugins-dist/status":
            precondition(query == [URLQueryItem(name:"remote",value:"0")])
            data = #"{"stage_enabled":true,"plugins":{"one":{"installed":true,"has_update":true},"two":{"staged_ready":true}}}"#
        case "api/runtimes/status":
            precondition(query == [URLQueryItem(name:"remote",value:"1")])
            data = #"{"runtimes":{"safe":{"install_url":"https://example.com/"},"unsafe":{"install_url":"https://name:pw@example.com/"}}}"#
        case "api/update/status":
            precondition(method == "GET")
            data = #"{"frozen":true,"update_ready":true,"staged":{"version":"2.0"}}"#
        case "api/update/apply":
            precondition(method == "POST")
            data = #"{"ok":true}"#
        case "api/update/clients":
            data = #"{"clients":[{"ip":"::1","port":7729}]}"#
        case "api/skills/dist/install":
            precondition(method == "POST" && contentType == "application/json")
            precondition(String(decoding: body, as: UTF8.self) == #"{"name":"good"}"#)
            data = #"{"installed":1}"#
        case "api/plugins-dist/good/refresh", "api/runtimes/good/refresh":
            precondition(method == "POST" && query == [URLQueryItem(name:"force",value:"1"),URLQueryItem(name:"background",value:"1")])
            data = #"{"ok":true}"#
        default: fatalError(url.path)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main struct Test {
 static func main() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CatalogInterceptor.self]
    let transport = URLSession(configuration: config)
    defer { transport.invalidateAndCancel() }
    let api = TaskManagerAPI(baseURL: try TaskManagerAPI.serverURL("https://fixture.invalid/work/"),
                             token: "fixture-token", transport: transport)
    let skills=try await api.nativeUpdateSkills()
    assert(skills.bundleAvailable == true && skills.skills.first?.contentID(home: skills.home) == "skills/category/good/SKILL.md")
    let p=try await api.nativeUpdatePlugins(remote: false)
    assert(p.plugins["one"]?.awaitingStage(stageEnabled: true) == true && p.plugins["two"]?.isStaged == true)
    let rt=try await api.nativeUpdateRuntimes(remote: true)
    assert(rt.runtimes["safe"]?.officialInstallURL != nil && rt.runtimes["unsafe"]?.officialInstallURL == nil)
    let c=try await api.nativeUpdateClients()
    assert(c.clients.first?.address == "[::1]:7729")
    try await api.applyNativeServerUpdate(expectedVersion: "2.0")
    do { try await api.applyNativeServerUpdate(expectedVersion: "1.9"); fatalError("different staged version accepted") }
    catch TaskManagerAPI.Failure.invalidResponse {}
    try await api.installNativeUpdateSkill("good")
    try await api.refreshNativeUpdatePlugin("good")
    try await api.refreshNativeUpdateRuntime("good")
    do { try await api.refreshNativeUpdateRuntime("../other"); fatalError("invalid path accepted") }
    catch TaskManagerAPI.Failure.invalidURL {}
    print("PASS native Updates catalog routes, query, JSON, staged states and safe URLs")
 }
}
