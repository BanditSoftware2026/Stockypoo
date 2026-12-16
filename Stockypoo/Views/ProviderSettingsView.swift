import SwiftUI
import Security

enum MarketDataProviderOption: String, CaseIterable, Identifiable {
    case londonStrategicEdge
    case twelveData
    case alphaVantage

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .londonStrategicEdge:
            return "London Strategic Edge"
        case .twelveData:
            return "Twelve Data"
        case .alphaVantage:
            return "Alpha Vantage"
        }
    }

    var accountURL: URL {
        switch self {
        case .londonStrategicEdge:
            return URL(string: "https://londonstrategicedge.com/data")!
        case .twelveData:
            return URL(string: "https://twelvedata.com")!
        case .alphaVantage:
            return URL(string: "https://www.alphavantage.co/support/#api-key")!
        }
    }

    var summary: String {
        switch self {
        case .londonStrategicEdge:
            return "UK-listed shares, historical daily prices quoted in pence, dividends and stock splits."
        case .twelveData:
            return "Daily and historical market prices, plus exchange rates."
        case .alphaVantage:
            return "Legacy provider; Stockypoo now uses London Strategic Edge for UK corporate actions."
        }
    }
}

enum MarketDataCredentialError: LocalizedError {
    case keychainStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .keychainStatus(let status):
            return "Keychain could not save or retrieve the provider credential (status \(status))."
        }
    }
}

/// Stores provider API credentials locally in the device Keychain.
/// Credentials are deliberately not stored in Core Data or UserDefaults.
enum MarketDataCredentialStore {

    private static let service = "uk.banditsoftware.Stockypoo.marketdata"

    static func save(_ credential: String, for provider: MarketDataProviderOption) throws {
        let data = Data(credential.utf8)
        let account = provider.rawValue

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        guard updateStatus == errSecItemNotFound else {
            throw MarketDataCredentialError.keychainStatus(updateStatus)
        }

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw MarketDataCredentialError.keychainStatus(addStatus)
        }
    }

    static func credential(for provider: MarketDataProviderOption) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess, let data = result as? Data else {
            throw MarketDataCredentialError.keychainStatus(status)
        }

        return String(data: data, encoding: .utf8)
    }

    static func deleteCredential(for provider: MarketDataProviderOption) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MarketDataCredentialError.keychainStatus(status)
        }
    }
}

struct ProviderSettingsView: View {

    @Environment(\.dismiss) private var dismiss

    @State private var selectedProvider: MarketDataProviderOption = .twelveData
    @State private var apiKey = ""
    @State private var hasSavedCredential = false
    @State private var statusMessage: String?
    @State private var showingError = false
    @State private var isTestingConnection = false

    private var trimmedAPIKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Form {
            Section {
                Picker("Provider", selection: $selectedProvider) {
                    ForEach(MarketDataProviderOption.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }

                HStack(spacing: 12) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.title2)
                        .foregroundColor(.accentColor)
                        .frame(width: 36)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(selectedProvider.displayName)
                            .font(.headline)

                        Text(selectedProvider.summary)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }

                Link("Create or manage your provider account", destination: selectedProvider.accountURL)
            } header: {
                Text("Market-data provider")
            } footer: {
                Text("Each Stockypoo user connects their own provider account. Provider availability and permitted use depend on the provider's account and licence terms.")
            }

            Section {
                SecureField("API key", text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("Save API Key", action: saveCredential)
                        .disabled(trimmedAPIKey.isEmpty)

                    Spacer()

                    if hasSavedCredential {
                        Label("Saved on this device", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.green)
                    }
                }

                Button(action: testConnection) {
                    HStack {
                        if isTestingConnection {
                            ProgressView()
                        }
                        Text(isTestingConnection ? "Testing Connection…" : "Test Connection")
                    }
                }
                .disabled(isTestingConnection || trimmedAPIKey.isEmpty)

                if hasSavedCredential {
                    Button("Remove saved API key", role: .destructive, action: removeCredential)
                }
            } header: {
                Text("Account connection")
            } footer: {
                Text("Your API key is stored in Apple's Keychain on this device. It is not saved in Stockypoo's Core Data database or synchronised through iCloud. Test Connection checks that the selected provider accepts your key.")
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }

            Section {
                NavigationLink {
                    CorporateActionsSyncView()
                } label: {
                    Label("Sync Dividends & Splits", systemImage: "arrow.triangle.2.circlepath")
                }
            } header: {
                Text("Corporate actions")
            } footer: {
                Text("Synchronise dividend and stock split history for your active catalogue investments.")
            }
        }
        .navigationTitle("Provider Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") {
                    dismiss()
                }
            }
        }
        .onAppear(perform: loadCredential)
        .onChange(of: selectedProvider) { _ in
            apiKey = ""
            statusMessage = nil
            loadCredential()
        }
        .alert("Provider credential error", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(statusMessage ?? "An unexpected Keychain error occurred.")
        }
    }

    private func loadCredential() {
        do {
            apiKey = try MarketDataCredentialStore.credential(for: selectedProvider) ?? ""
            hasSavedCredential = !apiKey.isEmpty
        } catch {
            statusMessage = error.localizedDescription
            showingError = true
        }
    }

    private func saveCredential() {
        do {
            try MarketDataCredentialStore.save(trimmedAPIKey, for: selectedProvider)
            apiKey = trimmedAPIKey
            hasSavedCredential = true
            statusMessage = "Your API key has been saved securely on this device."
        } catch {
            statusMessage = error.localizedDescription
            showingError = true
        }
    }

    private func testConnection() {
        let key = trimmedAPIKey

        guard !key.isEmpty else { return }

        isTestingConnection = true
        statusMessage = nil

        Task {
            do {
                let message: String
                switch selectedProvider {
                case .londonStrategicEdge:
                    message = try await LondonStrategicEdgeProvider(apiKey: key).testConnection()
                case .twelveData:
                    message = try await TwelveDataProvider(apiKey: key).testConnection()
                case .alphaVantage:
                    message = try await AlphaVantageProvider(apiKey: key).testConnection()
                }
                statusMessage = message
            } catch {
                statusMessage = error.localizedDescription
            }

            isTestingConnection = false
        }
    }

    private func removeCredential() {
        do {
            try MarketDataCredentialStore.deleteCredential(for: selectedProvider)
            apiKey = ""
            hasSavedCredential = false
            statusMessage = "The saved API key has been removed from this device."
        } catch {
            statusMessage = error.localizedDescription
            showingError = true
        }
    }
}
