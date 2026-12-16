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

    private var isSyncing: Bool { isSyncingDividends || isSyncingSplits }

    var body: some View {
        Form {
            Section {
                DatePicker("History from", selection: $startDate, displayedComponents: .date)
                Text("Corporate-action events are synchronised from this date through today.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } header: {
                Text("History range")
            }

            Section {
                Button { synchroniseDividends(forceRefresh: false) } label: {
                    Label(isSyncingDividends ? "Syncing dividends…" : "Sync Dividends", systemImage: "calendar.badge dollar")
                }
                .disabled(isSyncing)

                Button { synchroniseDividends(forceRefresh: true) } label: {
                    Label("Force Refresh Dividends", systemImage: "arrow.clockwise")
                }
                .disabled(isSyncing)

                Text("Force refresh bypasses saved coverage and requests the full selected history again. Existing dividend events are preserved if the provider returns no events.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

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
                Text("Refreshes stock splits first, then imports dividend events and automatically credits eligible historical payments to portfolios.")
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
                Text("Stockypoo also schedules corporate-action synchronisation in the background. Successful stock syncs are saved individually, and unfinished work resumes in a later run.")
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

    private func provider() throws -> AlphaVantageProvider {
        guard let key = try MarketDataCredentialStore.credential(for: .alphaVantage),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CorporateActionsSyncError.missingAPIKey
        }
        return AlphaVantageProvider(apiKey: key)
    }

    private func synchroniseDividends(forceRefresh: Bool = false) {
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

                // Entitlements depend on the split-adjusted share count on the
                // ex-dividend date, so refresh split history before backfilling.
                let splitSummary = try await MarketDataStockSplitCatalogueSyncService()
                    .synchroniseActiveStocks(
                        from: start,
                        through: end,
                        using: alphaVantage,
                        in: syncContext
                    )
                splitResult = "Prepared split history: \(splitSummary.succeededCount) successful, \(splitSummary.failedCount) failed."
                try await syncContext.perform {
                    if syncContext.hasChanges { try syncContext.save() }
                }

                let summary = try await MarketDataDividendCatalogueSyncService().synchroniseActiveStocks(
                    from: start,
                    through: end,
                    using: alphaVantage,
                    in: syncContext,
                    processPayments: splitSummary.failedCount == 0
                        && splitSummary.pendingCount == 0,
                    forceRefresh: forceRefresh
                ) { completed, total, symbol in
                    DispatchQueue.main.async {
                        dividendProgress = "\(completed)/\(total)"
                        currentDividendStock = symbol
                    }
                }
                let paymentStatus = summary.paymentsDeferred
                    ? "payments deferred until split history completes"
                    : "\(summary.paymentsProcessedCount) historical payments credited, \(summary.paymentsFailedCount) individual payment failures"
                let paymentError = summary.paymentProcessingError.map { "; payment processing issue: \($0)" } ?? ""
                let refreshLabel = forceRefresh ? "Force refresh completed:" : "Completed:"
                dividendResult = "\(refreshLabel) \(summary.succeededCount) successful, \(summary.failedCount) sync failures, \(summary.pendingCount) queued; \(summary.insertedOrUpdatedCount) dividend events inserted or refreshed, \(paymentStatus)\(paymentError); \(summary.deletedCount) events removed."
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

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Save and test your Alpha Vantage API key in Provider Settings before synchronising corporate actions."
        }
    }
}