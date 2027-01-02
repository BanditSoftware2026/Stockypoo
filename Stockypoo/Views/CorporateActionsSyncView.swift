import SwiftUI
import CoreData

@MainActor
struct CorporateActionsSyncView: View {
    @Environment(\.dismiss) private var dismiss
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
    @State private var dividendStockDetails: String?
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
                Text("Corporate-action events are synchronised from this date through today, subject to your LSE plan's history allowance.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            } header: {
                Text("History range")
            }

            Section {
                NavigationLink("Add Dividend Manually") { ManualDividendView() }
                NavigationLink("Add Stock Split Manually") { ManualStockSplitView() }
                NavigationLink("Record Cash Acquisition") { CashAcquisitionView() }
                NavigationLink("Ticker Change or Delisting") { StockListingChangeView() }
                NavigationLink("Manage Manual Entries") { ManualCorporateActionsView() }
            }

            Section {
                Button { synchroniseDividends() } label: {
                    HStack {
                        if isSyncingDividends { ProgressView() }
                        Label(isSyncingDividends ? "Syncing dividends…" : "Sync Dividends", systemImage: "dollarsign.arrow.circlepath")
                    }
                }
                .disabled(isSyncing)

                Button {
                    synchroniseDividends(forceRefresh: true)
                } label: {
                    Label("Force Refresh Dividends", systemImage: "arrow.clockwise")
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
                Text("Uses your London Strategic Edge connection to refresh UK stock splits first, then imports dividend events and automatically credits eligible historical payments to portfolios.")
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
                    Text(splitResult == nil ? splitProgress : "Finished")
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
                Text("Uses London Strategic Edge corporate-action reference data. Split events are stored separately and cached independently from prices and dividends.")
            }

            Section {
                Text("Both operations use your saved London Strategic Edge API key. A failure during dividend synchronisation does not prevent you from running stock-split synchronisation, and vice versa.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Text("Stockypoo also schedules corporate-action synchronisation in the background. Successful stock syncs are saved individually, and unfinished work resumes in a later run.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle("Corporate Actions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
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

    private func effectiveDateRange(
        using provider: LondonStrategicEdgeProvider
    ) async throws -> (start: Date, end: Date, limitedStart: Date?) {
        let (requestedStart, end) = dateRange()
        guard let availableStart = try await provider.referenceHistoryStartDate(),
              requestedStart < availableStart else {
            return (requestedStart, end, nil)
        }
        return (availableStart, end, availableStart)
    }

    private func provider() throws -> LondonStrategicEdgeProvider {
        guard let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CorporateActionsSyncError.missingAPIKey
        }
        return LondonStrategicEdgeProvider(apiKey: key)
    }

    private func synchroniseDividends(forceRefresh: Bool = false) {
        guard !isSyncing else { return }
        isSyncingDividends = true
        dividendResult = nil
        dividendFailureDetails = nil
        dividendStockDetails = nil
        dividendProgress = "Preparing…"
        currentDividendStock = ""

        Task {
            guard DataActivityCoordinator.shared.beginActivity() else {
                isSyncingDividends = false
                return
            }
            let syncContext = PersistenceController.shared.container.newBackgroundContext()
            syncContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            do {
                let lseProvider = try provider()
                let range = try await effectiveDateRange(using: lseProvider)
                let start = range.start
                let end = range.end

                // Entitlements depend on the split-adjusted share count on the
                // ex-dividend date, so refresh split history before backfilling.
                let splitSummary = try await MarketDataStockSplitCatalogueSyncService()
                    .synchroniseActiveStocks(
                        from: start,
                        through: end,
                        using: lseProvider,
                        in: syncContext
                    )
                splitResult = "Prepared split history: \(splitSummary.succeededCount) successful, \(splitSummary.failedCount) failed."
                try await syncContext.perform {
                    if syncContext.hasChanges { try syncContext.save() }
                }

                let summary = try await MarketDataDividendCatalogueSyncService().synchroniseActiveStocks(
                    from: start,
                    through: end,
                    using: lseProvider,
                    in: syncContext,
                    forceRefresh: forceRefresh,
                    processPayments: splitSummary.failedCount == 0
                        && splitSummary.pendingCount == 0
                ) { completed, total, symbol in
                    DispatchQueue.main.async {
                        dividendProgress = "\(completed)/\(total)"
                        currentDividendStock = symbol
                    }
                }
                let paymentStatus = summary.paymentsDeferred
                    ? "payments deferred (processing not requested or dividend catalogue incomplete)"
                    : "\(summary.paymentsProcessedCount) historical payments credited, \(summary.paymentsFailedCount) payment failures; skipped: \(summary.noEntitlementCount) without eligible shares, \(summary.missingPaymentDateCount) missing payment date, \(summary.futurePaymentDateCount) not yet payable, \(summary.nonCashEventCount) non-cash events, \(summary.beforePortfolioStartCount) before portfolio start date"
                let paymentError = summary.paymentProcessingError.map { "; payment processing issue: \($0)" } ?? ""
                let rangeNotice = range.limitedStart.map { " Plan history begins \($0.formatted(date: .abbreviated, time: .omitted))." } ?? ""
                let emptyDividendSymbols = summary.symbolsWithNoEvents.isEmpty
                    ? ""
                    : "; no events returned for: \(summary.symbolsWithNoEvents.joined(separator: ", "))"
                let refreshStatus = forceRefresh ? " (forced full-range refresh)" : ""
                dividendResult = "Completed\(refreshStatus): \(summary.succeededCount) successful, \(summary.failedCount) sync failures, \(summary.pendingCount) queued; \(summary.downloadedEventCount) events returned, \(summary.insertedOrUpdatedCount) inserted or refreshed, \(paymentStatus)\(paymentError); \(summary.deletedCount) removed\(emptyDividendSymbols).\(rangeNotice)"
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
            isSyncingDividends = false
            DataActivityCoordinator.shared.endActivity()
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
            guard DataActivityCoordinator.shared.beginActivity() else {
                isSyncingSplits = false
                return
            }
            let syncContext = PersistenceController.shared.container.newBackgroundContext()
            syncContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
            do {
                let lseProvider = try provider()
                let range = try await effectiveDateRange(using: lseProvider)
                let start = range.start
                let end = range.end
                let summary = try await MarketDataStockSplitCatalogueSyncService().synchroniseActiveStocks(
                    from: start,
                    through: end,
                    using: lseProvider,
                    in: syncContext
                ) { completed, total, symbol in
                    DispatchQueue.main.async {
                        splitProgress = "\(completed)/\(total)"
                        currentSplitStock = symbol
                    }
                }
                let rangeNotice = range.limitedStart.map { " Plan history begins \($0.formatted(date: .abbreviated, time: .omitted))." } ?? ""
                let emptySplitSymbols = summary.symbolsWithNoEvents.isEmpty
                    ? ""
                    : "; no events returned for: \(summary.symbolsWithNoEvents.joined(separator: ", "))"
                splitResult = "Completed: \(summary.succeededCount) successful, \(summary.failedCount) failed, \(summary.pendingCount) queued; \(summary.downloadedEventCount) events returned, \(summary.importedCount) imported or refreshed; \(summary.deletedCount) removed\(emptySplitSymbols).\(rangeNotice)"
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
            isSyncingSplits = false
            DataActivityCoordinator.shared.endActivity()
        }
    }
}

private enum CorporateActionsSyncError: LocalizedError {
    case missingAPIKey

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Save and test your London Strategic Edge API key in Provider Settings before synchronising UK corporate actions."
        }
    }
}

@MainActor
struct ManualCorporateActionsView: View {
    @Environment(\.managedObjectContext) private var context

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "exDate", ascending: false)],
        predicate: NSPredicate(format: "sourceIdentifier == %@", ManualDividendService.sourceIdentifier)
    )
    private var manualDividends: FetchedResults<MarketDividendEvent>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "effectiveDate", ascending: false)],
        predicate: NSPredicate(format: "sourceIdentifier == %@", ManualStockSplitService.sourceIdentifier)
    )
    private var manualSplits: FetchedResults<StockSplitEvent>


    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "executedAt", ascending: false)],
        predicate: NSPredicate(format: "sourceIdentifier == %@", CashAcquisitionService.sourceIdentifier)
    )
    private var acquisitionSales: FetchedResults<TradeTransaction>

    /// One row per acquisition, however many portfolios it closed.
    private var acquisitions: [TradeTransaction] {
        var seen = Set<String>()
        return acquisitionSales.filter { sale in
            seen.insert("\(sale.stock?.id?.uuidString ?? "")|\(sale.executedAt?.timeIntervalSince1970 ?? 0)").inserted
        }
    }

    private enum DeletionConfirmation {
        case dividend(MarketDividendEvent)
        case split(StockSplitEvent)
        case acquisition(TradeTransaction)

        var title: String {
            switch self {
            case .dividend:
                return "Delete this manual dividend?"
            case .split:
                return "Delete this manual stock split?"
            case .acquisition:
                return "Delete this cash acquisition?"
            }
        }

        var buttonTitle: String {
            switch self {
            case .dividend:
                return "Delete Dividend"
            case .split:
                return "Delete Stock Split"
            case .acquisition:
                return "Delete Acquisition"
            }
        }

        var message: String {
            switch self {
            case .dividend:
                return "Any credited cash and its dividend tax entry will be reversed. A matching provider dividend may then be processed instead."
            case .split:
                return "Holdings, later dividend entitlements, capital gains tax and performance history will be recalculated."
            case .acquisition:
                return "Every portfolio it closed gets its shares back. Cash, later dividends, capital gains tax and performance history will be recalculated."
            }
        }
    }

    @State private var deletionConfirmation: DeletionConfirmation?
    @State private var isDeleting = false
    @State private var message: String?
    @State private var errorMessage: String?
    @State private var showingError = false

    var body: some View {
        List {
            Section {
                if manualDividends.isEmpty {
                    Text("No manually entered dividends.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(manualDividends, id: \.objectID) { event in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(event.stock?.symbol ?? "Stock") — \(event.exDate?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")")
                                    .font(.body)
                                Text("\(event.amountPerShare?.stringValue ?? "—") \(event.currencyCode ?? "") per share · paid \(event.paymentDate?.formatted(date: .abbreviated, time: .omitted) ?? "date not set")")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                deletionConfirmation = .dividend(event)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(isDeleting)
                            .accessibilityLabel("Delete manual dividend")
                            .help("Delete this manually entered dividend")
                        }
                    }
                }
            } header: {
                Text("Manual dividends")
            }

            Section {
                if manualSplits.isEmpty {
                    Text("No manually entered stock splits.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(manualSplits, id: \.objectID) { split in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(split.stock?.symbol ?? "Stock") — \(split.effectiveDate?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")")
                                    .font(.body)
                                Text("\(split.actionType.displayName): \(split.numerator?.stringValue ?? "—") new for \(split.denominator?.stringValue ?? "—") old")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                deletionConfirmation = .split(split)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(isDeleting)
                            .accessibilityLabel("Delete manual stock split")
                            .help("Delete this manually entered stock split")
                        }
                    }
                }
            } header: {
                Text("Manual stock splits")
            }


            Section {
                if acquisitions.isEmpty {
                    Text("No cash acquisitions.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(acquisitions, id: \.objectID) { sale in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(sale.stock?.symbol ?? "Stock") — \(sale.executedAt?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")")
                                    .font(.body)
                                Text("\(sale.pricePerShare?.stringValue ?? "—") \(sale.tradeCurrencyCode ?? "") per share")
                                    .font(.footnote)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                deletionConfirmation = .acquisition(sale)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(isDeleting)
                            .accessibilityLabel("Delete cash acquisition")
                        }
                    }
                }
            } header: {
                Text("Manual cash acquisitions")
            }

            ManualListingChangesSection()

            if let message {
                Section {
                    Text(message)
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("Manage Manual Entries")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            deletionConfirmation?.title ?? "Confirm deletion",
            isPresented: Binding(
                get: { deletionConfirmation != nil },
                set: { isPresented in
                    if !isPresented { deletionConfirmation = nil }
                }
            )
        ) {
            Button(deletionConfirmation?.buttonTitle ?? "Delete", role: .destructive) {
                guard let confirmation = deletionConfirmation else { return }
                switch confirmation {
                case .dividend(let event):
                    Task { await deleteDividend(event) }
                case .split(let split):
                    Task { await deleteSplit(split) }
                case .acquisition(let sale):
                    Task { await deleteAcquisition(sale) }
                }
            }
            Button("Cancel", role: .cancel) {
                deletionConfirmation = nil
            }
        } message: {
            Text(deletionConfirmation?.message ?? "")
        }
        .alert("Unable to remove entry", isPresented: $showingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage ?? "An unexpected error occurred.")
        }
    }

    @MainActor
    private func deleteDividend(_ event: MarketDividendEvent) async {
        guard !isDeleting else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isDeleting = true
        defer {
            isDeleting = false
        }
        do {
            let issue = try await ManualCorporateActionDeletionService()
                .deleteDividend(event, in: context)
            message = issue.map {
                "Dividend removed. Reprocessing a matching provider event needs attention: \($0)"
            } ?? "Dividend removed. Cash, tax and performance history have been updated."
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }


    @MainActor
    private func deleteAcquisition(_ sale: TradeTransaction) async {
        guard !isDeleting else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isDeleting = true
        defer {
            isDeleting = false
        }
        do {
            let issue = try await ManualCorporateActionDeletionService()
                .deleteCashAcquisition(containing: sale, in: context)
            message = issue.map {
                "Acquisition removed, but updating dividends or performance needs attention: \($0)"
            } ?? "Acquisition removed. Shares, cash, dividends, tax and performance history have been recalculated."
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }

    @MainActor
    private func deleteSplit(_ split: StockSplitEvent) async {
        guard !isDeleting else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            showingError = true
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isDeleting = true
        defer {
            isDeleting = false
        }
        do {
            let issue = try await ManualCorporateActionDeletionService()
                .deleteSplit(split, in: context)
            message = issue.map {
                "Split removed. Reprocessing affected dividends needs attention: \($0)"
            } ?? "Split removed. Holdings, dividends, tax and performance history have been recalculated."
        } catch {
            errorMessage = error.localizedDescription
            showingError = true
        }
    }
}

@MainActor
struct ManualDividendView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "symbol", ascending: true)])
    private var stocks: FetchedResults<Stock>

    @State private var stockID: NSManagedObjectID?
    @State private var exDate = Date()
    @State private var paymentDate = Date()
    @State private var amountText = ""
    @State private var message: String?
    @State private var isConfirming = false
    @State private var isSaving = false

    private var amount: Decimal? {
        Decimal(string: amountText.replacingOccurrences(of: ",", with: "."))
    }

    private var selectedStock: Stock? {
        stocks.first(where: { $0.objectID == stockID })
    }

    private var dividendDefinition: StockDividendDefinition? {
        selectedStock?.manualDividendDefinition
    }

    private var confirmationAmount: String {
        guard let definition = dividendDefinition else { return amountText }
        if definition.confirmationUnit == "p" {
            return "\(amountText)p"
        }
        return "\(amountText) \(definition.confirmationUnit)"
    }

    var body: some View {
        Form {
            Picker("Stock", selection: $stockID) {
                Text("Choose").tag(NSManagedObjectID?.none)
                ForEach(stocks, id: \.objectID) { stock in
                    Text("\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
                        .tag(Optional(stock.objectID))
                }
            }
            if let selectedStock {
                LabeledContent("Selected stock", value: "\(selectedStock.companyName ?? selectedStock.symbol ?? "Investment") (\(selectedStock.symbol ?? "—"))")
            }
            DatePicker("Ex-date", selection: $exDate, displayedComponents: .date)
            DatePicker("Payment date", selection: $paymentDate, displayedComponents: .date)
            TextField(dividendDefinition?.amountUnitLabel ?? "Amount per share", text: $amountText)
                .keyboardType(.decimalPad)

            Button("Add Dividend") { isConfirming = true }
                .disabled(stockID == nil || amount == nil || isSaving)

            if let message {
                Text(message).font(.footnote)
            }
        }
        .navigationTitle("Add Dividend")
        .onChange(of: stockID) { _ in
            amountText = ""
        }
        .alert("Confirm dividend", isPresented: $isConfirming) {
            Button("Add") { Task { await save() } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Add \(confirmationAmount) per share? You can remove it later from Manage Manual Entries.")
        }
    }

    @MainActor
    private func save() async {
        guard !isSaving, let stock = selectedStock, let amount else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isSaving = true
        do {
            let event = try ManualDividendService().add(
                stock: stock,
                exDate: exDate,
                paymentDate: paymentDate,
                amountPerShare: amount,
                in: context
            )
            try context.save()
            _ = try await DividendAutoProcessingService().processMaturedDividends(in: context)

            let request: NSFetchRequest<DividendRecord> = DividendRecord.fetchRequest()
            request.predicate = NSPredicate(format: "dividendEventID == %@", event.id! as NSUUID)
            let credited = try context.count(for: request)
            message = credited > 0
                ? "Saved and credited to \(credited) portfolio(s)."
                : "Saved, but not credited. Check the payment date has passed and shares were held before the ex-date."
            amountText = ""
        } catch {
            message = error.localizedDescription
        }
        isSaving = false
    }
}

@MainActor
struct ManualStockSplitView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "symbol", ascending: true)])
    private var stocks: FetchedResults<Stock>

    @State private var stockID: NSManagedObjectID?
    @State private var effectiveDate = Date()
    @State private var newShares = ""
    @State private var oldShares = "1"
    @State private var message: String?
    @State private var isConfirming = false

    private func number(_ text: String) -> Decimal? {
        Decimal(string: text.replacingOccurrences(of: ",", with: "."))
    }

    var body: some View {
        Form {
            Picker("Stock", selection: $stockID) {
                Text("Choose").tag(NSManagedObjectID?.none)
                ForEach(stocks, id: \.objectID) { stock in
                    Text("\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
                        .tag(Optional(stock.objectID))
                }
            }
            if let selectedStock = stocks.first(where: { $0.objectID == stockID }) {
                LabeledContent("Selected stock", value: "\(selectedStock.companyName ?? selectedStock.symbol ?? "Investment") (\(selectedStock.symbol ?? "—"))")
            }
            DatePicker("Effective date", selection: $effectiveDate, displayedComponents: .date)
            Section("For a 4-for-1 split, enter 4 new and 1 old") {
                LabeledContent("New shares") {
                    TextField("New", text: $newShares)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Old shares") {
                    TextField("Old", text: $oldShares)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                }
            }

            Button("Add Split") { isConfirming = true }
                .disabled(stockID == nil || number(newShares) == nil || number(oldShares) == nil)

            if let message {
                Text(message).font(.footnote)
            }
        }
        .navigationTitle("Add Stock Split")
        .alert("Confirm stock split", isPresented: $isConfirming) {
            Button("Add") { save() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Add a \(newShares)-for-\(oldShares) split? You can remove it later from Manage Manual Entries.")
        }
    }

    private func save() {
        guard let stockID,
              let new = number(newShares),
              let old = number(oldShares),
              let stock = stocks.first(where: { $0.objectID == stockID }) else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            try ManualStockSplitService().add(
                stock: stock,
                effectiveDate: effectiveDate,
                newShares: new,
                oldShares: old,
                in: context
            )
            try context.save()

            // Share counts changed, so redraw the performance history.
            let holdingRequest: NSFetchRequest<Holding> = Holding.fetchRequest()
            holdingRequest.predicate = NSPredicate(format: "stock == %@", stock)
            for holding in try context.fetch(holdingRequest) {
                guard let portfolio = holding.portfolio else { continue }
                try PortfolioPerformanceSnapshotService().repairSnapshots(
                    for: portfolio,
                    from: ManualDividendService.utcDay(effectiveDate),
                    using: PortfolioCashHistoryService(),
                    in: context
                )
            }
            if context.hasChanges { try context.save() }
            message = "Split saved."
            newShares = ""
        } catch {
            message = error.localizedDescription
        }
    }
}
