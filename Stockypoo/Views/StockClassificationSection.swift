import SwiftUI
import CoreData

/// Sector and industry for one catalogue stock: provider values, manual
/// overrides and an explicit provider refresh.
@MainActor
struct StockClassificationSection: View {
    @Environment(\.managedObjectContext) private var context
    @ObservedObject var stock: Stock
    /// Called when the person taps refresh, not on the automatic first check.
    var onManualRefresh: () -> Void = {}
    @FetchRequest(sortDescriptors: []) private var catalogue: FetchedResults<Stock>

    @State private var sectorDraft = ""
    @State private var industryDraft = ""
    @State private var message: String?
    @State private var isRefreshing = false
    @State private var hasStartedInitialRefresh = false
    @State private var showingReplaceConfirmation = false

    var body: some View {
        Section {
            LabeledContent("Sector", value: stock.classification.sector ?? "Unclassified")
            LabeledContent("Industry", value: stock.classification.industry ?? "Unclassified")
            if let providerSector = StockClassification.cleaned(stock.providerSector),
               providerSector != stock.classification.sector {
                LabeledContent("Provider sector", value: providerSector)
            }
            if let fetchedAt = stock.providerClassificationFetchedAt {
                LabeledContent("Provider", value: stock.classificationProvider ?? "—")
                LabeledContent("Last checked", value: fetchedAt.formatted(date: .abbreviated, time: .shortened))
                if let updatedAt = stock.providerClassificationUpdatedAt {
                    LabeledContent("Provider updated", value: updatedAt.formatted(date: .abbreviated, time: .omitted))
                }
            }

            field("Manual sector", text: $sectorDraft, suggestions: sectorSuggestions)
            field("Manual industry", text: $industryDraft, suggestions: industrySuggestions)
            Button("Save manual classification") {
                saveManual(sector: sectorDraft, industry: industryDraft)
            }

            if isRefreshing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Checking company classification…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Button(isRefreshing ? "Refreshing…" : "Refresh from London Strategic Edge") {
                onManualRefresh()
                refresh()
            }
                .disabled(isRefreshing)
            if stock.classification.hasManualOverride {
                Button("Replace manual entries with provider data", role: .destructive) {
                    showingReplaceConfirmation = true
                }
                .disabled(stock.providerSector == nil && stock.providerIndustry == nil)
            }
        } header: {
            Text("Classification")
        } footer: {
            Text(message ?? "A manual entry overrides the provider. Leave it blank to use the provider's value.")
        }
        .onAppear {
            loadDrafts()
            refreshIfNeeded()
        }
        .confirmationDialog("Remove your manual entries?", isPresented: $showingReplaceConfirmation,
                            titleVisibility: .visible) {
            Button("Replace", role: .destructive) {
                saveManual(sector: "", industry: "")
                loadDrafts()
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, suggestions: [String]) -> some View {
        HStack {
            TextField(title, text: text)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { value in
                        Button(value) { text.wrappedValue = value }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .accessibilityLabel("Choose \(title.lowercased())")
            }
        }
    }

    /// Combines the standard sector catalogue with any existing custom values.
    private var sectorSuggestions: [String] {
        StockClassification.standardSectors + suggestions(\.sector).filter { !StockClassification.standardSectors.contains($0) }
    }

    /// Uses the selected sector's standard industries, retaining existing custom values.
    private var industrySuggestions: [String] {
        let standard = StockClassification.standardIndustries(for: sectorDraft)
        let existing = suggestions(\.industry)
        return standard + existing.filter { !standard.contains($0) }
    }

    /// Names already used in the catalogue, to keep spellings consistent.
    private func suggestions(_ value: KeyPath<StockClassification, String?>) -> [String] {
        Set(catalogue.compactMap { $0.classification[keyPath: value] }).sorted()
    }

    private func loadDrafts() {
        sectorDraft = stock.manualSector ?? ""
        industryDraft = stock.manualIndustry ?? ""
    }

    private func saveManual(sector: String, industry: String) {
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            try StockClassificationService(context: context)
                .saveManual(sector: sector, industry: industry, for: stock)
            message = "Classification saved."
        } catch {
            message = "Unable to save: \(error.localizedDescription)"
        }
    }

    /// Existing catalogue entries are checked once automatically. A failed
    /// request remains eligible for another attempt the next time the screen opens.
    private func refreshIfNeeded() {
        guard !hasStartedInitialRefresh,
              stock.providerClassificationFetchedAt == nil else { return }
        hasStartedInitialRefresh = true
        refresh()
    }

    private func refresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        message = nil
        Task { @MainActor in
            guard DataActivityCoordinator.shared.beginActivity() else {
                message = DataActivityCoordinator.clearingMessage
                isRefreshing = false
                return
            }
            message = await refreshedMessage()
            isRefreshing = false
            DataActivityCoordinator.shared.endActivity()
        }
    }

    /// Refreshes the stock from the provider and returns the message to show.
    @MainActor
    private func refreshedMessage() async -> String {
        do {
            guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                  !apiKey.isEmpty else {
                return LondonStrategicEdgeError.invalidAPIKey.localizedDescription
            }
            let found = try await StockClassificationService(context: context)
                .refresh(stock, using: LondonStrategicEdgeProvider(apiKey: apiKey))
            return found
                ? "Provider data updated."
                : "No London Strategic Edge profile matched \(stock.symbol ?? "?") (\(stock.countryCode ?? "?"), \(stock.companyName ?? "?"))."
        } catch {
            return error.localizedDescription
        }
    }
}
