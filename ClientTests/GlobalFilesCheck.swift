import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class FilesPeer: URLProtocol {
    static var pending: [(URLRequest) -> (Int, Data)] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(!Self.pending.isEmpty, "Unexpected Files request")
        let (status, body) = Self.pending.removeFirst()(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct GlobalFilesCheck {
    static func main() async throws {
        if let fixture = CommandLine.arguments.dropFirst().first {
            try await checkPlainHTTP(fixture)
            return
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FilesPeer.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = TaskManagerAPI(baseURL: try TaskManagerAPI.serverURL("https://fixture.invalid/prefix/"),
                                 token: "tests-only", transport: session)
        let file = #"{"id":"safe-id","filename":"../synthetic.txt","size":17,"content_type":"text/plain","sender_ip":"127.0.0.1","task_id":"A B","uploaded_at":1}"#
        FilesPeer.pending.append { request in
            precondition(request.url?.path == "/prefix/api/files" && request.httpMethod == "GET")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer tests-only")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(query == [.init(name: "q", value: "北京 &"), .init(name: "source", value: "Lab/1"),
                                   .init(name: "task_id", value: "A B"), .init(name: "limit", value: "200")])
            return (200, Data("""
                {"files":[\(file)],"facets":{"sources":["Lab/1"],"total_count":1,"total_size":17}}
                """.utf8))
        }
        let catalog = try await api.globalFiles(GlobalFileQuery(text: " 北京 & ", source: "Lab/1", taskID: "A B"))
        precondition(catalog.files.first?.localName == "synthetic.txt" && catalog.files.first?.taskId == "A B")
        FilesPeer.pending.append { request in
            precondition(request.url?.path == "/prefix/api/files/safe-id/archive")
            return (200, Data(#"{"kind":"zip","members":[{"path":"a/","is_dir":true,"size":0}]}"#.utf8))
        }
        let archive = try await api.globalFileArchive(id: "safe-id")
        precondition(archive.members.first?.isDir == true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let bytes = Data([0, 255, 116, 10])
        for preview in [true, false] {
            FilesPeer.pending.append { request in
                precondition(request.url?.path == "/prefix/api/files/safe-id/download")
                precondition(request.value(forHTTPHeaderField: "Range") == (preview ? "bytes=0-1048576" : nil))
                return (preview ? 206 : 200, bytes)
            }
            let output = dir.appendingPathComponent(preview ? "preview" : "original")
            try await api.downloadGlobalFile(id: "safe-id", textPreview: preview, to: output)
            let fetched = try Data(contentsOf: output)
            precondition(fetched == bytes)
        }
        let upload = GlobalFileUpload(filename: "synthetic.txt", bytes: Data("fixture upload bytes\n".utf8),
                                      contentType: "text/plain", description: "Sample", source: "Fixture", taskID: "A B")
        let wire = try upload.multipart(boundary: "test")
        let wireText = String(decoding: wire, as: UTF8.self)
        precondition(wireText.contains("name=\"task_id\"\r\n\r\nA B\r\n"))
        precondition(wireText.contains("filename=\"synthetic.txt\"\r\nContent-Type: text/plain\r\n\r\nfixture upload bytes\n"))
        FilesPeer.pending.append { request in
            precondition(request.url?.path == "/prefix/api/files" && request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=TaskManager-") == true)
            return (201, Data(file.utf8))
        }
        let uploaded = try await api.uploadGlobalFile(upload)
        precondition(uploaded.id == "safe-id")
        FilesPeer.pending.append { request in
            precondition(request.httpMethod == "DELETE" && request.url?.path == "/prefix/api/files/safe-id")
            return (200, Data(#"{"deleted":"safe-id","blob_deleted":true}"#.utf8))
        }
        try await api.deleteGlobalFile(id: "safe-id")
        precondition(FilesPeer.pending.isEmpty)
        print("PASS global Files queries/auth, archive metadata, capped fixture range and original bytes, multipart upload and delete receipt")
    }
    // Exercise the real app HTTP transport, not the injected URLProtocol.
    private static func checkPlainHTTP(_ fixture: String) async throws {
        let api = TaskManagerAPI(baseURL: try TaskManagerAPI.serverURL(fixture), token: "simulator-only")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TMFile-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let expected = Data("# Synthetic file preview\ndef sample_total(a, b):\n    return a + b\n".utf8)
        for preview in [true, false] {
            let url = dir.appendingPathComponent(preview ? "preview.py" : "original.py")
            try await api.downloadGlobalFile(id: "python-fixture", textPreview: preview, to: url)
            let downloaded = try Data(contentsOf: url)
            precondition(downloaded == expected, "The real HTTP transport must preserve bytes")
        }
        let invalid = dir.appendingPathComponent("denied.py")
        do {
            try await api.downloadResource(["api", "files", "python-fixture", "download"],
                headers: ["Range": "bytes=0-1048576"], to: invalid)
            preconditionFailure("An original download must reject partial responses")
        } catch TaskManagerAPI.Failure.http(206) {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            precondition(Set(names) == ["preview.py", "original.py"], "Do not publish rejected bodies or leave staging files")
        }
        let file = dir.appendingPathComponent("resumable.txt")
        var payload = Data(repeating: 120, count: 1024 * 1024)
        payload.append(Data(repeating: 121, count: 1024 * 1024))
        payload.append(Data("last".utf8))
        try payload.write(to: file)
        do {
            _ = try await api.uploadResumableGlobalFile(file, contentType: "text/plain",
                description: "Synthetic", source: "Fixture", taskID: "test-task") { _, _ in }
            preconditionFailure("An interrupted upload must not claim success")
        } catch TaskManagerAPI.Failure.http(503) {
            // The fixture rejects re-sending the first chunk. It expects init to resume at 1 MiB.
        }
        let result = try await api.uploadResumableGlobalFile(file, contentType: "text/plain",
            description: "Synthetic", source: "Fixture", taskID: "test-task") { _, _ in }
        precondition(result.id == "dedup-fixture" && result.size == payload.count)
        let instant = try await api.uploadResumableGlobalFile(file, contentType: "text/plain",
            description: "Synthetic", source: "Fixture", taskID: "test-task") { _, _ in }
        precondition(instant.id == result.id)
        print("PASS digest, acknowledged offset reconciliation, manual resumption from 1 MiB, verified finalize and instant duplicate")
        print("PASS real HTTP range preview (206), full original download (200), and rejection without staging residue")
    }

}
