import Foundation
import CryptoKit

@main struct BridgeCipherCheck {
    static func main() throws {
        let key = SymmetricKey(size: .bits256)
        let data = try BridgeCipher.seal("private chat message", key: key, binding: "request.1")
        precondition(String(data: data, encoding: .utf8)?.contains("private chat message") != true)
        let plaintext = try BridgeCipher.open(String.self, data: data, key: key, binding: "request.1")
        precondition(plaintext == "private chat message")
        do {
            _ = try BridgeCipher.open(String.self, data: data, key: key, binding: "request.2")
            preconditionFailure("wrong request binding accepted")
        } catch {}
        do {
            _ = try BridgeCipher.open(String.self, data: data, key: SymmetricKey(size: .bits256), binding: "request.1")
            preconditionFailure("wrong key accepted")
        } catch {}
        var corrupted = data
        corrupted[corrupted.startIndex + 15] ^= 1
        do {
            _ = try BridgeCipher.open(String.self, data: corrupted, key: key, binding: "request.1")
            preconditionFailure("tampered ciphertext accepted")
        } catch {}
        print("Bridge encryption checks passed")
    }
}
