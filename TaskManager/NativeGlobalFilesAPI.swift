import Foundation
import CryptoKit

struct GlobalFile: Decodable, Identifiable, Sendable {
    let id: String
    let filename: String
    let size: Int64
    let contentType: String?
    let description: String?
    let source: String?
    let senderIp: String?
    let taskId: String?
    let uploadedAt: Date?
    let sha256: String?
    let sha1: String?
    let md5: String?

    var localName: String {
        let name = filename.components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).last ?? ""
        return name.isEmpty || name == "." || name == ".." || name.utf8.count > 245 ? "file" : name
    }
}

enum GlobalFileReferenceError: LocalizedError {
    case destinationChanged, fileChanged, unknownReceipt

    var errorDescription: String? {
        switch self {
        case .destinationChanged: "The session changed or is locked. Reopen the picker and choose the destination again."
        case .fileChanged: "The file changed. Reopen its details before trying again."
        case .unknownReceipt: "The reference may have been added. Check the session’s files before trying again."
        }
    }
}

extension Conversation {
    var canReceiveFileReference: Bool {
        locked == false && isExternalWs != true && id != "agents" && !id.isEmpty
            && id.utf8.count <= 128 && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
    }
}

struct GlobalFileQuery: Equatable, Sendable {
    var text = ""
    var source = ""
    var taskID = ""

    var items: [URLQueryItem] {
        [("q", text), ("source", source), ("task_id", taskID)].compactMap { name, raw in
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : URLQueryItem(name: name, value: value)
        } + [URLQueryItem(name: "limit", value: "200")]
    }
}

struct GlobalFileCatalog: Decodable, Sendable {
    struct Facets: Decodable, Sendable {
        let sources: [String]
        let totalCount: Int
        let totalSize: Int64
    }
    let files: [GlobalFile]
    let facets: Facets
}

struct GlobalFileArchive: Decodable, Sendable {
    struct Member: Decodable, Sendable {
        let path: String
        let isDir: Bool
        let size: Int64
    }
    let kind: String
    let members: [Member]
}

struct GlobalFileUpload: Sendable {
    static let maxBytes = 16 * 1024 * 1024
    let filename: String
    let bytes: Data
    let contentType: String
    let description: String
    let source: String
    let taskID: String

    enum Failure: LocalizedError {
        case tooLarge, invalidName
        var errorDescription: String? {
            switch self {
            case .tooLarge: "Uploads in this app are limited to 16 MB. Use the Web Files module for larger or resumable uploads."
            case .invalidName: "This file has a name that cannot safely be uploaded."
            }
        }
    }

    func multipart(boundary: String) throws -> Data {
        guard bytes.count <= Self.maxBytes else { throw Failure.tooLarge }
        guard !filename.isEmpty, filename.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalidName }
        let safeName = filename.replacingOccurrences(of: "\\", with: "_").replacingOccurrences(of: "\"", with: "_")
        let safeType = contentType.rangeOfCharacter(from: .controlCharacters) == nil ? contentType : "application/octet-stream"
        var data = Data()
        for (key, value) in [("description", description), ("source", source), ("task_id", taskID)] where !value.isEmpty {
            data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(safeType)\r\n\r\n".utf8))
        data.append(bytes)
        data.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return data
    }
}

enum ResumableFileError: LocalizedError {
    case notRegular, tooLarge, changed, conflictingMetadata, invalidReceipt, unconfirmedCommit
    var errorDescription: String? {
        switch self {
        case .notRegular: "Choose a regular file to upload."
        case .tooLarge: "The selected file exceeds the 10 GB app limit."
        case .changed: "The file changed during upload. Choose the current file again."
        case .conflictingMetadata: "An unfinished upload already uses these bytes with different details. Use the original file name and metadata to resume."
        case .invalidReceipt: "The server returned an unexpected upload receipt."
        case .unconfirmedCommit: "The server may have saved this file. Close this pane and refresh Files before trying again."
        }
    }
}

private struct FilesUploadIdentity: Encodable, Sendable {
    let sha256: String
    let size: Int64
    let filename: String
    let contentType: String
    let description: String
    let source: String
    let taskId: String?
}

private struct FilesUploadProgress: Decodable {
    let id: UUID
    let sha256: String
    let expectedSize: Int64
    let receivedSize: Int64
    let offset: Int64
    let filename: String
    let contentType: String
    let description: String
    let source: String
    let taskId: String?

    func check(_ identity: FilesUploadIdentity, id expectedID: UUID? = nil) throws {
        guard expectedID == nil || expectedID == id, sha256 == identity.sha256,
              expectedSize == identity.size, receivedSize == offset,
              (0...identity.size).contains(offset) else { throw ResumableFileError.invalidReceipt }
        guard filename == identity.filename, contentType == identity.contentType,
              description == identity.description, source == identity.source,
              (taskId ?? "") == (identity.taskId ?? "") else {
            throw ResumableFileError.conflictingMetadata
        }
    }
}

private struct FilesUploadReceipt: Decodable {
    let status: String
    let file: GlobalFile?
    let upload: FilesUploadProgress?
    let verified: Bool?

    func result(_ identity: FilesUploadIdentity) throws -> GlobalFile {
        guard status == "instant" || (status == "finalized" && verified == true),
              let file, !file.id.isEmpty, file.sha256 == identity.sha256, file.size == identity.size,
              file.filename == identity.filename, file.contentType == identity.contentType,
              (file.description ?? "") == identity.description, (file.source ?? "") == identity.source,
              (file.taskId ?? "") == (identity.taskId ?? "") else { throw ResumableFileError.unconfirmedCommit }
        return file
    }
}

extension TaskManagerAPI {
    func uploadResumableGlobalFile(_ url: URL, contentType: String, description: String, source: String, taskID: String,
                                   progress: @Sendable (Int64, Int64) async -> Void) async throws -> GlobalFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let initial = try url.resourceValues(forKeys: keys)
        guard initial.isRegularFile == true, let length = initial.fileSize, length >= 0 else {
            throw ResumableFileError.notRegular
        }
        let size = Int64(length)
        guard size <= 10 * 1024 * 1024 * 1024 else { throw ResumableFileError.tooLarge }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let blockSize = 1024 * 1024
        var hashed: Int64 = 0
        var hash = SHA256()
        while let block = try input.read(upToCount: blockSize), !block.isEmpty {
            try Task.checkCancellation()
            hashed += Int64(block.count)
            guard hashed <= size else { throw ResumableFileError.changed }
            hash.update(data: block)
        }
        let checkUnchanged = {
            // Recreate the URL to avoid cached resource values.
            let fresh = try URL(fileURLWithPath: url.path).resourceValues(forKeys: keys)
            guard fresh.fileSize == initial.fileSize, fresh.contentModificationDate == initial.contentModificationDate,
                  hashed == size else { throw ResumableFileError.changed }
        }
        try checkUnchanged()
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-+=,@[]() ")
        let scalars = url.lastPathComponent.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let name = scalars.map { allowed.contains($0) || (0x4e00...0x9fff).contains($0.value) ? String($0) : "_" }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let uploadName = String(name.suffix(200)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let identity = FilesUploadIdentity(
            sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), size: size,
            filename: uploadName.isEmpty ? "unnamed" : uploadName, contentType: contentType,
            description: description, source: source, taskId: taskID.isEmpty ? nil : taskID)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let body = try encoder.encode(identity)
        let collection = ["api", "files", "upload"]
        // Init itself reuses an existing blob or a partial upload. Calling /check
        // separately is unnecessary and can create a second logical file record.
        try Task.checkCancellation()
        let started: FilesUploadReceipt
        do {
            started = try await request(collection + ["init"], method: "POST", body: body, timeout: 60)
        } catch let Failure.http(status) where (400..<500).contains(status) && status != 408 {
            throw Failure.http(status)
        } catch {
            throw ResumableFileError.unconfirmedCommit
        }
        if started.status == "instant" || started.status == "finalized" {
            return try started.result(identity)
        }
        guard ["new", "resume"].contains(started.status), var remote = started.upload else {
            throw ResumableFileError.unconfirmedCommit
        }
        try remote.check(identity)
        let uploadID = remote.id
        let route = collection + [uploadID.uuidString.lowercased()]
        await progress(remote.offset, size)
        while remote.offset < size {
            try Task.checkCancellation()
            let start = remote.offset
            try input.seek(toOffset: UInt64(start))
            let count = Int(min(size - start, Int64(blockSize)))
            guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else {
                throw ResumableFileError.changed
            }
            let end = start + Int64(chunk.count)
            do {
                let ack: FilesUploadProgress = try await request(route, method: "PATCH", body: chunk,
                    contentType: "application/octet-stream",
                    headers: ["Content-Range": "bytes \(start)-\(end - 1)/\(size)"], timeout: 60)
                try ack.check(identity, id: uploadID)
                guard ack.offset == end else { throw ResumableFileError.invalidReceipt }
                remote = ack
            } catch {
                // Never blindly replay a chunk; reconcile the server offset once.
                try Task.checkCancellation()
                if error is ResumableFileError { throw error }
                let status: FilesUploadProgress = try await request(route)
                try status.check(identity, id: uploadID)
                guard status.offset > start else { throw error }
                remote = status
            }
            await progress(remote.offset, size)
        }
        try checkUnchanged()
        try Task.checkCancellation()
        do {
            let finished: FilesUploadReceipt = try await request(route + ["finalize"], method: "POST", timeout: 600)
            return try finished.result(identity)
        } catch let Failure.http(status) where [400, 401, 403, 413, 422].contains(status) {
            throw Failure.http(status)
        } catch {
            throw ResumableFileError.unconfirmedCommit
        }
    }
}

extension TaskManagerAPI {
    func globalFiles(_ query: GlobalFileQuery) async throws -> GlobalFileCatalog {
        try await request(["api", "files"], query: query.items)
    }

    func globalFile(id: String) async throws -> GlobalFile {
        try await request(["api", "files", id])
    }

    func globalFileArchive(id: String) async throws -> GlobalFileArchive {
        try await request(["api", "files", id, "archive"], query: [.init(name: "limit", value: "800")])
    }

    /// A shareable address, not an authenticated request. Never include an auth token.
    func globalFileDownloadURL(id: String) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~"))
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), !id.contains("\\"),
              let segment = id.addingPercentEncoding(withAllowedCharacters: allowed),
              var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil else { return nil }
        if parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        parts.percentEncodedPath += "/api/files/" + segment + "/download"
        parts.query = nil
        parts.fragment = nil
        guard let url = parts.url, Self.sameOrigin(url, baseURL) else { return nil }
        return url
    }

    func downloadGlobalFile(id: String, textPreview: Bool = false, to destination: URL) async throws {
        try await downloadResource(["api", "files", id, "download"],
                               headers: textPreview ? ["Range": "bytes=0-1048576"] : [:],
                               allowedStatuses: textPreview ? [200, 206] : [200], to: destination)
    }

    func uploadGlobalFile(_ file: GlobalFileUpload) async throws -> GlobalFile {
        let boundary = "TaskManager-" + UUID().uuidString
        return try await request(["api", "files"], method: "POST", body: file.multipart(boundary: boundary),
                                 contentType: "multipart/form-data; boundary=\(boundary)")
    }

    func deleteGlobalFile(id: String) async throws {
        struct Receipt: Decodable { let deleted: String }
        let receipt: Receipt = try await request(["api", "files", id], method: "DELETE")
        guard receipt.deleted == id else { throw Failure.invalidResponse }
    }
}

extension TaskManagerAPI {
    func globalFileTextPreview(id: String) async throws -> String {
        try await request(["api", "files", id, "preview"], rawText: true)
    }
}
