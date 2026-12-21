import Foundation
import Security
import SwiftUI

enum ServerCredential {
    private static let service = Bundle.main.bundleIdentifier ?? "com.taskmanager.ios"

    static func read(_ server: String) throws -> String {
        var query = attributes(server)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            throw KeychainError()
        }
        return secret
    }

    static func save(_ token: String, for server: String) throws {
        let query = attributes(server)
        if token.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError()
            }
            return
        }

        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KeychainError() }
        } else if status != errSecSuccess {
            throw KeychainError()
        }
    }

    private static func attributes(_ server: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: server
        ]
    }

    private struct KeychainError: LocalizedError {
        var errorDescription: String? { "The server token could not be accessed in Keychain." }
    }
}

struct ServerSettings: View {
    let currentAddress: String
    let allowCancel: Bool
    let onConnect: (TaskManagerAPI) -> Void
    let onDemo: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("taskManagerProfiles") private var profileData = Data()
    private var profiles: [String] {
        var saved = (try? JSONDecoder().decode([String].self, from: profileData)) ?? []
        if !currentAddress.isEmpty && !saved.contains(currentAddress) { saved.append(currentAddress) }
        return saved
    }
    @State private var address = ""
    @State private var token = ""
    @State private var testing = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if !profiles.isEmpty {
                    Section("Saved servers") {
                        ForEach(profiles, id: \.self) { server in
                            Button(server) { address = server }
                                .disabled(testing)
                        }
                    }
                }
                Section {
                    TextField("https://example.invalid or http://192.168.1.10:7729", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Server URL")
                        .onChange(of: address) { _, newAddress in
                            token = ""
                            if profiles.contains(newAddress) {
                                do { token = try ServerCredential.read(newAddress) }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    SecureField("Optional access token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if TaskManagerAPI.isPlaintextHTTP(address) {
                        Label("This connection uses plain HTTP. Anything sent over it can be read or changed on the network.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                            .accessibilityIdentifier("server-plaintext-warning")
                    }
                } header: {
                    Text("Task Manager server")
                } footer: {
                    Text("Enter the HTTP or HTTPS address of your Task Manager instance (IP or hostname). HTTPS certificate and host are verified. If the server requires TM_TOKEN for changes, enter it here.")
                }
                .disabled(testing)
                if let error {
                    Text(error).foregroundStyle(.red)
                        .accessibilityIdentifier("server-connection-error")
                }
                Section {
                    if testing { ProgressView("Connecting…") }
                    Button("Open Demo Workspace", action: onDemo)
                        .disabled(testing)
                }
            }
            .navigationTitle("Connect")
            .toolbar {
                if allowCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(testing)
                    }
                }
            }
            .pagePrimaryAction("Connect", icon: "arrow.right",
                               enabled: !testing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                Task { await connect() }
            }
            .interactiveDismissDisabled(testing)
            .onAppear {
                address = currentAddress
                do {
                    token = try ServerCredential.read(currentAddress)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    @MainActor private func connect() async {
        guard !testing else { return }
        testing = true
        error = nil
        defer { testing = false }
        do {
            let url = try TaskManagerAPI.serverURL(address)
            let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            let client = TaskManagerAPI(baseURL: url, token: cleanToken)
            try await client.checkConnection()
            try ServerCredential.save(cleanToken, for: url.absoluteString)
            if !profiles.contains(url.absoluteString) || profileData.isEmpty {
                let updated = Array(Set(profiles + [url.absoluteString])).sorted()
                profileData = try JSONEncoder().encode(updated)
            }
            onConnect(client)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
