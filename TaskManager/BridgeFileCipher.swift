import Foundation
import CryptoKit

/// The asset envelope is itself encrypted as part of BridgeReplyEnvelope.
/// CloudKit stores only the opaque encrypted CKAsset and its record fields.
struct BridgeAttachmentReceipt: Codable, Equatable, Sendable {
    let bytes: Int
    let chunks: Int
    let sha256: String
}

/// Chunked authenticated encryption so a larger attachment does not need
/// multiple whole-file copies in memory. No plaintext temp file is retained
/// by this component; callers own and remove the initial server download.
enum BridgeFileCipher {
    static let chunkSize = 512 * 1024
    static let maximumBytes = 32 * 1024 * 1024
    private static let magic = Data("TMBF1".utf8)

    enum Failure: LocalizedError {
        case invalid, tooLarge, destinationExists
        var errorDescription: String? {
            switch self {
            case .invalid: "The encrypted Bridge attachment could not be verified."
            case .tooLarge: "This file exceeds the 32 MB Bridge transfer limit. Use the normal server connection."
            case .destinationExists: "The destination file already exists."
            }
        }
    }

    private static func aad(_ binding: String, index: Int, size: Int, total: Int) -> Data {
        Data("\(binding).asset.v1.\(index).\(size).\(total)".utf8)
    }

    private static func digest(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    private static func destination(_ url: URL) throws -> FileHandle {
        guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else {
            throw Failure.destinationExists
        }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes) else {
            throw Failure.invalid
        }
        return try FileHandle(forWritingTo: url)
    }

    static func encrypt(source: URL, target: URL, key: SymmetricKey, binding: String) throws -> BridgeAttachmentReceipt {
        guard source.isFileURL, target.isFileURL else { throw Failure.invalid }
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let total = values.fileSize, total >= 0 else { throw Failure.invalid }
        guard total <= maximumBytes else { throw Failure.tooLarge }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try destination(target)
        var success = false
        defer {
            try? output.close()
            if !success { try? FileManager.default.removeItem(at: target) }
        }
        try output.write(contentsOf: magic)
        var hashed = SHA256()
        var read = 0, index = 0
        while read < total {
            let count = min(chunkSize, total - read)
            let bytes = try exact(input, count)
            hashed.update(data: bytes)
            let box = try AES.GCM.seal(bytes, using: key,
                                      authenticating: aad(binding, index: index, size: count, total: total))
            guard let sealed = box.combined, sealed.count == count + 28 else { throw Failure.invalid }
            try output.write(contentsOf: sealed)
            read += count; index += 1
        }
        guard (try input.read(upToCount: 1))?.isEmpty != false else { throw Failure.invalid }
        try output.synchronize()
        success = true
        return .init(bytes: total, chunks: index, sha256: digest(hashed.finalize()))
    }

    static func decrypt(source: URL, destination target: URL, receipt: BridgeAttachmentReceipt,
                        key: SymmetricKey, binding: String) throws {
        guard source.isFileURL, target.isFileURL, receipt.bytes >= 0, receipt.bytes <= maximumBytes,
              receipt.chunks == (receipt.bytes + chunkSize - 1) / chunkSize,
              receipt.sha256.count == 64 else { throw Failure.invalid }
        let encryptedSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard encryptedSize == magic.count + receipt.bytes + receipt.chunks * 28 else { throw Failure.invalid }
        guard !FileManager.default.fileExists(atPath: target.path) else { throw Failure.destinationExists }
        let stage = target.deletingLastPathComponent().appendingPathComponent(".bridge-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: stage) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard try exact(input, magic.count) == magic else { throw Failure.invalid }
        let output = try destination(stage)
        defer { try? output.close() }
        var hashed = SHA256()
        var written = 0
        for index in 0..<receipt.chunks {
            let count = min(chunkSize, receipt.bytes - written)
            let ciphertext = try exact(input, count + 28)
            let box = try AES.GCM.SealedBox(combined: ciphertext)
            let bytes = try AES.GCM.open(box, using: key,
                                         authenticating: aad(binding, index: index, size: count, total: receipt.bytes))
            guard bytes.count == count else { throw Failure.invalid }
            hashed.update(data: bytes)
            try output.write(contentsOf: bytes)
            written += count
        }
        guard written == receipt.bytes, digest(hashed.finalize()) == receipt.sha256,
              (try input.read(upToCount: 1))?.isEmpty != false else { throw Failure.invalid }
        try output.synchronize()
        try output.close()
        try FileManager.default.moveItem(at: stage, to: target)
    }

    private static func exact(_ input: FileHandle, _ count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try input.read(upToCount: count - data.count), !chunk.isEmpty else { throw Failure.invalid }
            data.append(chunk)
        }
        return data
    }
}
