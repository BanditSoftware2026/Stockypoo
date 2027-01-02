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
        .navigationTitle("Listing Change")
        .alert("Confirm listing change", isPresented: $isConfirming) {
            Button("Confirm") { save() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("You can remove it later from Manage Manual Entries.")
        }
    }

    private func save() {
        guard let stock = selectedStock else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            let service = StockListingChangeService()
            if type == .delisting {
                try service.delist(stock, effectiveDate: effectiveDate, in: context)
            } else {
                try service.changeTicker(
                    of: stock, to: newSymbol, companyName: newName,
                    effectiveDate: effectiveDate, in: context
                )
            }
            message = "Saved."
            stockID = nil
            newSymbol = ""
            newName = ""
        } catch {
            message = error.localizedDescription
        }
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
        .confirmationDialog(
            "Delete this listing change?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Change", role: .destructive) { removePending() }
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
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            try StockListingChangeService().remove(event, in: context)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
