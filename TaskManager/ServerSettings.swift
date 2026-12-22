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
    @State private var authenticationExpanded = false
    @State private var testing = false
    @State private var error: String?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case address, token }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !profiles.isEmpty {
                        Menu {
                            ForEach(profiles, id: \.self) { server in
                                Button {
                                    focusedField = nil
                                    address = server
                                } label: {
                                    if server == address {
                                        Label(server, systemImage: "checkmark")
                                    } else {
                                        Text(server)
                                    }
                                }
                                .accessibilityIdentifier("saved-server:" + server)
                            }
                        } label: {
                            HStack {
                                Label("Saved servers", systemImage: "server.rack")
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                    }
                    TextField("https://server.example.com", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .address)
                        .accessibilityLabel("Server URL")
                        .onChange(of: address) { _, newAddress in
                            // Only look up a credential for an exact saved server.
                            loadCredential(for: newAddress)
                        }
                    if TaskManagerAPI.isPlaintextHTTP(address) {
                        Label("HTTP is not encrypted. Use it on a trusted network.",
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.footnote)
                            .accessibilityIdentifier("server-plaintext-warning")
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text("Enter your Task Manager server’s HTTP or HTTPS address, including the port if needed.")
                }
                .disabled(testing)

                Section {
                    DisclosureGroup(isExpanded: $authenticationExpanded) {
                        SecureField("Optional access token", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .token)
                        Text("Use the Task Manager access token if your server requires one.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("Authentication", systemImage: "lock")
                            .accessibilityIdentifier("server-authentication")
                    }
                }
                .disabled(testing)

                if testing {
                    Section { ProgressView("Connecting…") }
                } else if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("server-connection-error")
                    }
                }

                Section {
                    Button("Open Demo Workspace", action: onDemo)
                        .disabled(testing)
                }
            }
            .navigationTitle("Connect to Server")
            .toolbar {
                if allowCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.disabled(testing)
                    }
                }
            }
            .pagePrimaryAction("Connect", icon: "arrow.right",
                               enabled: !testing && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                focusedField = nil
                Task { await connect() }
            }
            .interactiveDismissDisabled(testing)
            .onAppear {
                address = currentAddress
                loadCredential(for: currentAddress)
            }
        }
    }

    @MainActor private func loadCredential(for server: String) {
        error = nil
        token = ""
        guard profiles.contains(server) else { return }
        do {
            token = try ServerCredential.read(server)
            if !token.isEmpty { authenticationExpanded = true }
        } catch {
            self.error = error.localizedDescription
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
            // Keep the last successful connection at the top of Saved servers.
            // Failed attempts don't reorder or create a profile.
            let connected = url.absoluteString
            let updated = [connected] + profiles.filter { $0 != connected }
            if updated != profiles || profileData.isEmpty {
                profileData = try JSONEncoder().encode(updated)
            }
            onConnect(client)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
