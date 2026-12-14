import SwiftUI
import CoreData

struct CorporateActionsSyncView: View {
    @State private var startDate: Date

    init() {
        let savedTimestamp = UserDefaults.standard.double(forKey: "Stockypoo.corporateActions.historyStartDate")
        let defaultDate = Calendar(identifier: .gregorian).date(
            from: DateComponents(year: 2000, month: 1, day: 1)
        ) ?? Date()
        _startDate = State(initialValue: savedTimestamp > 0
            ? Date(timeIntervalSince1970: savedTimestamp)
            : defaultDate)
    }
    @State private var isSyncingExchangeRates = false
    @State private var exchangeRateResult: String?
    @State private var exchangeRateFailureDetails: String?
    @State private var isSyncingDividends = false
    @State private var isSyncingSplits = false
    @State private var dividendProgress = "Not started"
    @State private var splitProgress = "Not started"
    @State private var dividendResult: String?
    @State private var splitResult: String?
    @State private var dividendFailureDetails: String?
    @State private var splitFailureDetails: String?
    @State private var currentDividendStock = ""
    @State private var currentSplitStock = ""
    @State private var errorMessage: String?
    @State private var showingError = false

    private var isSyncing: Bool { isSyncingExchangeRates || isSyncingDividends || isSyncingSplits }

    var body: some View {
        Form {
            Section {
                DatePicker("History from", selection: $startDate, displayedComponents: .date)
                Text("Stockypoo will synchronise events from this date through today. Previously covered date ranges are skipped, with a correction lookback for newer data.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } header: {
                Text("History range")
            }

            Section {
                Button(action: synchroniseExchangeRates) {
                    HStack {
                        if isSyncingExchangeRates { ProgressView() }
                        Label(
                            isSyncingExchangeRates ? "Syncing exchange rates…" : "Sync Exchange Rates",
                            systemImage: "arrow.left.arrow.right.circle"
                        )
                    }
                }
                .disabled(isSyncing)

                if isSyncingExchangeRates {
                    Text("Downloading daily USD/GBP history from London Strategic Edge…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Text(exchangeRateResult ?? "Not started")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if let exchangeRateFailureDetails {
                        Text(exchangeRateFailureDetails)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Foreign exchange history")
            } footer: {
                Text("Uses London Strategic Edge GBP/USD daily bid closes, inverted and stored as USD to GBP. History begins in September 2009; recent rates are refreshed with a seven-day correction lookback.")
            }

            Section {
                Button(action: synchroniseDividends) {
                    HStack {
                        if isSyncingDividends { ProgressView() }
                        Label(isSyncingDividends ? "Syncing dividends…" : "Sync Dividends", systemImage: "calendar.badge dollar")
                    }
                }
                .disabled(isSyncing)

                if isSyncingDividends {
                    ProgressView(value: dividendProgressValue)
                    Text(currentDividendStock.isEmpty ? dividendProgress : "Dividends: \(currentDividendStock) (\(dividendProgress))")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Text(dividendResult ?? dividendProgress)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if let dividendFailureDetails {
                        Text(dividendFailureDetails)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Dividend history")
            } footer: {
                Text("Uses your saved Alpha Vantage account and the existing dividend-event cache.")
            }

            Section {
                Button(action: synchroniseSplits) {
                    HStack {
                        if isSyncingSplits { ProgressView() }
                        Label(isSyncingSplits ? "Syncing stock splits…" : "Sync Stock Splits", systemImage: "arrow.left.arrow.right")
                    }
                }
                .disabled(isSyncing)

                if isSyncingSplits {
                    ProgressView(value: splitProgressValue)
                    Text(currentSplitStock.isEmpty ? splitProgress : "Splits: \(currentSplitStock) (\(splitProgress))")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } else {
                    Text(splitResult ?? splitProgress)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if let splitFailureDetails {
                        Text(splitFailureDetails)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Stock split history")
            } footer: {
                Text("Split events are stored separately and cached independently from prices and dividends.")
            }

            Section {
                Text("Each operation runs independently. A failure during dividend synchronisation does not prevent you from running stock-split synchronisation, and vice versa.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("Stockypoo also schedules daily FX and corporate-action synchronisation in the background. FX history is saved in date chunks; successful stock syncs are saved individually, and unfinished work resumes in a later run.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Market Data Sync")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: startDate) { newValue in
            UserDefaults.standard.set(
                newValue.timeIntervalSince1970,
                forKey: "Stockypoo.corporateActions.historyStartDate"
            )
        }
        .alert("Unable to synchronise", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "An unexpected error occurred.")
        }
    }

    private var dividendProgressValue: Double {
        progressFraction(from: dividendProgress)
    }

    private var splitProgressValue: Double {
        progressFraction(from: splitProgress)
    }

    private func progressFraction(from text: String) -> Double {
        let parts = text.split(separator: "/")
        guard parts.count == 2,
              let completed = Double(parts[0]),
              let total = Double(parts[1]), total > 0 else { return 0 }
        return completed / total
    }

    private func dateRange() -> (Date, Date) {
        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let startComponents = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: startDate
        )
        let endComponents = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: Date()
        )

        let start = utcCalendar.date(from: startComponents) ?? startDate
        let end = utcCalendar.date(from: endComponents) ?? Date()
        return (start, end)
    }

    private func synchroniseExchangeRates() {
        guard !isSyncing else { return }
        isSyncingExchangeRates = true
        exchangeRateResult = nil
        exchangeRateFailureDetails = nil

        Task {
            defer { isSyncingExchangeRates = false }
            let syncContext = PersistenceController.shared.container.newBackgroundContext()
            syncContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            do {
                guard let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                      !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CorporateActionsSyncError.missingLondonStrategicEdgeAPIKey
                }

                var utcCalendar = Calendar(identifier: .gregorian)
                utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
                let earliestAvailableDate = utcCalendar.date(
                    from: DateComponents(year: 2009, month: 9, day: 25)
                ) ?? Date()
                let (requestedStart, end) = dateRange()
                let start = max(earliestAvailableDate, requestedStart)
                let provider = LondonStrategicEdgeProvider(apiKey: key)
                let summary = try await MarketDataExchangeRateSyncService().synchronise(
                    from: start,
                    through: end,
                    using: provider,
                    in: syncContext
                )

                exchangeRateResult = "Completed: \(summary.importedCount) new rates, \(summary.updatedCount) refreshed across \(summary.requestedRangeCount) date ranges."
            } catch {
                await syncContext.perform { syncContext.rollback() }
                exchangeRateFailureDetails = error.localizedDescription
                exchangeRateResult = "Failed"
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }

    private func provider() throws -> AlphaVantageProvider {
        guard let key = try MarketDataCredentialStore.credential(for: .alphaVantage),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CorporateActionsSyncError.missingAPIKey
        }
        return AlphaVantageProvider(apiKey: key)
    }

    private func synchroniseDividends() {
        guard !isSyncing else { return }
        isSyncingDividends = true
        dividendResult = nil
        dividendFailureDetails = nil
        dividendProgress = "Preparing…"
        currentDividendStock = ""

        Task {
            defer { isSyncingDividends = false }
            let syncContext = PersistenceController.shared.container.newBackgroundContext()
            syncContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            do {
                let alphaVantage = try provider()
                let (start, end) = dateRange()
                let summary = try await MarketDataDividendCatalogueSyncService().synchroniseActiveStocks(
                    from: start,
                    through: end,
                    using: alphaVantage,
                    in: syncContext
                ) { completed, total, symbol in
                    DispatchQueue.main.async {
                        dividendProgress = "\(completed)/\(total)"
                        currentDividendStock = symbol
                    }
                }
                dividendResult = "Completed: \(summary.succeededCount) successful, \(summary.failedCount) failed, \(summary.pendingCount) queued for a later run, \(summary.importedCount) events imported or refreshed; \(summary.deletedCount) removed."
                dividendProgress = "Finished"
                if summary.failedCount > 0 {
                    dividendFailureDetails = summary.results.compactMap {
                        guard let message = $0.failureMessage else { return nil }
                        return "\($0.symbol): \(message)"
                    }.joined(separator: "\n")
                    errorMessage = dividendFailureDetails
                    showingError = true
                }
            } catch {
                await syncContext.perform { syncContext.rollback() }
                errorMessage = error.localizedDescription
                showingError = true
                dividendProgress = "Failed"
            }
        }
    }

    private func synchroniseSplits() {
        guard !isSyncing else { return }
        isSyncingSplits = true
        splitResult = nil
        splitFailureDetails = nil
        splitProgress = "Preparing…"
        currentSplitStock = ""

        Task {
            defer { isSyncingSplits = false }
            let syncContext = PersistenceController.shared.container.newBackgroundContext()
            syncContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            do {
                let alphaVantage = try provider()
                let (start, end) = dateRange()
                let summary = try await MarketDataStockSplitCatalogueSyncService().synchroniseActiveStocks(
                    from: start,
                    through: end,
                    using: alphaVantage,
                    in: syncContext
                ) { completed, total, symbol in
                    DispatchQueue.main.async {
                        splitProgress = "\(completed)/\(total)"
                        currentSplitStock = symbol
                    }
                }
                splitResult = "Completed: \(summary.succeededCount) successful, \(summary.failedCount) failed, \(summary.pendingCount) queued for a later run, \(summary.importedCount) split events imported or refreshed; \(summary.deletedCount) removed."
                splitProgress = "Finished"
                if summary.failedCount > 0 {
                    splitFailureDetails = summary.results.compactMap {
                        guard let message = $0.failureMessage else { return nil }
                        return "\($0.symbol): \(message)"
                    }.joined(separator: "\n")
                    errorMessage = splitFailureDetails
                    showingError = true
                }
            } catch {
                await syncContext.perform { syncContext.rollback() }
                errorMessage = error.localizedDescription
                showingError = true
                splitProgress = "Failed"
            }
        }
    }
}

private enum CorporateActionsSyncError: LocalizedError {
    case missingAPIKey
    case missingLondonStrategicEdgeAPIKey

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Save and test your Alpha Vantage API key in Provider Settings before synchronising corporate actions."
        case .missingLondonStrategicEdgeAPIKey:
            return "Save your London Strategic Edge API key in Provider Settings before synchronising exchange rates."
        }
    }
}