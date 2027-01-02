import SwiftUI
import CoreData

@MainActor
struct StockListingChangeView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "symbol", ascending: true)],
        predicate: NSPredicate(format: "isActive == YES")
    )
    private var stocks: FetchedResults<Stock>

    @State private var type = StockListingEventType.tickerChange
    @State private var stockID: NSManagedObjectID?
    @State private var effectiveDate = Date()
    @State private var newSymbol = ""
    @State private var newName = ""
    @State private var message: String?
    @State private var isConfirming = false
    @State private var isSaving = false

    private var selectedStock: Stock? { stocks.first { $0.objectID == stockID } }

    private var canSave: Bool {
        selectedStock != nil && (type == .delisting
            || !newSymbol.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        Form {
            Picker("Change", selection: $type) {
                Text("Ticker change").tag(StockListingEventType.tickerChange)
                Text("Delisting").tag(StockListingEventType.delisting)
            }
            .pickerStyle(.segmented)

            Picker("Stock", selection: $stockID) {
                Text("Choose").tag(NSManagedObjectID?.none)
                ForEach(stocks, id: \.objectID) { stock in
                    Text("\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
                        .tag(Optional(stock.objectID))
                }
            }
            DatePicker("Effective date", selection: $effectiveDate, in: ...Date(), displayedComponents: .date)

            if type == .tickerChange {
                TextField("New ticker", text: $newSymbol)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("New company name (optional)", text: $newName)
            } else {
                Text("Purchases and price updates stop. Holdings keep their last price and can still be sold.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Button(type == .delisting ? "Record Delisting" : "Change Ticker") { isConfirming = true }
                .disabled(!canSave)

            if let message {
                Text(message).font(.footnote)
            }
        }
        // Nothing can be edited while the new ticker is looked up.
        .disabled(isSaving)
        .navigationTitle("Listing Change")
        .alert("Confirm listing change", isPresented: $isConfirming) {
            Button("Confirm") { Task { await save() } }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("You can remove it later from Manage Manual Entries.")
        }
    }

    private func save() async {
        guard !isSaving, let stock = selectedStock else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        isSaving = true
        defer {
            isSaving = false
            DataActivityCoordinator.shared.endActivity()
        }
        do {
            let service = StockListingChangeService()
            if type == .delisting {
                try service.delist(stock, effectiveDate: effectiveDate, in: context)
            } else {
                let listing = try await instrument(for: newSymbol, replacing: stock)
                try service.changeTicker(
                    of: stock, to: listing.symbol,
                    providerInstrumentID: listing.providerInstrumentID,
                    companyName: newName,
                    effectiveDate: effectiveDate, in: context
                )
            }
            message = "Saved."
            if type == .tickerChange {
                // Replace prices held under the old ticker straight away.
                do {
                    try await StalePriceRefreshService().importHistory(
                        for: stock,
                        from: stock.latestTickerChangeDate ?? effectiveDate,
                        in: context
                    )
                } catch {
                    message = "Saved, but prices were not updated: \(error.localizedDescription)"
                }
            }
            stockID = nil
            newSymbol = ""
            newName = ""
        } catch {
            message = error.localizedDescription
        }
    }

    private func instrument(
        for symbol: String,
        replacing stock: Stock
    ) async throws -> LondonStrategicEdgeInstrument {
        guard let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
              !key.isEmpty else {
            throw StalePriceRefreshError.missingCredential("London Strategic Edge")
        }
        guard let market = stock.londonStrategicEdgeMarket else {
            throw StockListingChangeError.instrumentNotFound
        }
        let found = try await LondonStrategicEdgeProvider(apiKey: key).instruments(
            withSymbol: symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            market: market
        )
        guard let match = StockListingChangeService.match(
            for: symbol, currencyCode: stock.currencyCode ?? "", in: found
        ) else {
            throw StockListingChangeError.instrumentNotFound
        }
        return match
    }
}

/// The listing changes shown within Manage Manual Entries.
@MainActor
struct ManualListingChangesSection: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "effectiveDate", ascending: false)])
    private var events: FetchedResults<StockListingEvent>

    @State private var pendingRemoval: StockListingEvent?
    @State private var errorMessage: String?

    var body: some View {
        Section {
            if events.isEmpty {
                Text("No ticker changes or delistings.")
                    .foregroundColor(.secondary)
            }
            ForEach(events, id: \.objectID) { event in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(event.stock?.symbol ?? "Stock") — \(event.effectiveDate?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown date")")
                        Text(detail(for: event))
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { pendingRemoval = event } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete listing change")
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        } header: {
            Text("Listing changes")
        }
        .alert(
            "Delete this listing change?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button("Delete Change", role: .destructive) { removePending() }
            Button("Cancel", role: .cancel) { }
        }
    }

    private func detail(for event: StockListingEvent) -> String {
        event.typeRawValue == StockListingEventType.delisting.rawValue
            ? "Delisted"
            : "Ticker changed from \(event.oldSymbol ?? "—") to \(event.newSymbol ?? "—")"
    }

    private func removePending() {
        guard let event = pendingRemoval else { return }
        pendingRemoval = nil
        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            return
        }
        // Read these first: removing the event deletes it.
        let stock = event.stock
        let changedOn = event.typeRawValue == StockListingEventType.tickerChange.rawValue
            ? event.effectiveDate
            : nil
        Task { @MainActor in
            defer { DataActivityCoordinator.shared.endActivity() }
            do {
                try StockListingChangeService().remove(event, in: context)
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            guard let stock, let changedOn else { return }
            // Replace the prices downloaded under the removed ticker.
            do {
                try await StalePriceRefreshService().importHistory(for: stock, from: changedOn, in: context)
            } catch {
                errorMessage = "Removed, but prices were not updated: \(error.localizedDescription)"
            }
        }
    }
}
