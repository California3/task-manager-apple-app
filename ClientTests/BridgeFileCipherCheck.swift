import Foundation
import CryptoKit

@main struct BridgeFileCipherCheck {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source")
        let sealed = folder.appendingPathComponent("cipher")
        let target = folder.appendingPathComponent("destination")
        let payload = Data((0..<(BridgeFileCipher.chunkSize * 2 + 7)).map { UInt8($0 % 251) })
        try payload.write(to: source)
        let key = SymmetricKey(size: .bits256)
        let receipt = try BridgeFileCipher.encrypt(source: source, target: sealed, key: key, binding: "fixture.request")
        precondition(receipt.bytes == payload.count && receipt.chunks == 3)
        try BridgeFileCipher.decrypt(source: sealed, destination: target, receipt: receipt, key: key, binding: "fixture.request")
        let decrypted = try Data(contentsOf: target)
        precondition(decrypted == payload)
        for name in ["wrong-key", "wrong-binding", "tampered", "truncated"] {
            let out = folder.appendingPathComponent(name)
            do {
                var file = sealed
                if name == "tampered" || name == "truncated" {
                    var bytes = try Data(contentsOf: sealed)
                    if name == "tampered" { bytes[bytes.startIndex + 100] ^= 1 }
                    else { bytes.removeLast() }
                    file = folder.appendingPathComponent(name + ".input")
                    try bytes.write(to: file)
                }
                try BridgeFileCipher.decrypt(source: file, destination: out, receipt: receipt,
                    key: name == "wrong-key" ? SymmetricKey(size: .bits256) : key,
                    binding: name == "wrong-binding" ? "other" : "fixture.request")
                preconditionFailure("invalid encrypted file accepted")
            } catch { precondition(!FileManager.default.fileExists(atPath: out.path)) }
        }
        print("PASS chunked authenticated Bridge file transfer, binding, tamper/truncation detection, cleanup")
    }
}
