import SwiftUI
import CoreData

@MainActor

struct CashAcquisitionView: View {
    @Environment(\.managedObjectContext) private var context
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "symbol", ascending: true)],
                  predicate: NSPredicate(format: "isActive == YES AND holdings.@count > 0"))
    private var stocks: FetchedResults<Stock>
    @State private var stockID: NSManagedObjectID?
    @State private var effectiveDate = Date()
    @State private var priceText = ""
    @State private var rateText = ""
    @State private var isConfirming = false
    @State private var message: String?
    private var stock: Stock? { stocks.first { $0.objectID == stockID } }
    private var currencyCode: String { stock?.currencyCode ?? CurrencyCode.gbp }
    private var fixedRate: Decimal? {
        if MarketDataCurrencyCode.isPence(currencyCode) { return Decimal(1) / 100 }
        return MarketDataCurrencyCode.normalized(currencyCode) == CurrencyCode.gbp ? 1 : nil
    }
    private var price: Decimal? { number(priceText) }
    private var rate: Decimal? { fixedRate ?? number(rateText) }
    var body: some View {
        Form {
            Picker("Stock", selection: $stockID) {
                Text("Choose").tag(NSManagedObjectID?.none)
                ForEach(stocks, id: \.objectID) { stock in
                    Text("\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
                        .tag(Optional(stock.objectID))
                }
            }
            if let stock {
                LabeledContent("Selected stock", value: "\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
            }
            DatePicker("Effective date", selection: $effectiveDate, in: ...Date(), displayedComponents: .date)
            LabeledContent("Offer per share (\(currencyCode))") {
                TextField("Price", text: $priceText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
            if fixedRate == nil {
                LabeledContent("GBP per 1 \(currencyCode)") {
                    TextField("Rate", text: $rateText).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
            }
            Button("Record Acquisition") { isConfirming = true }
                .disabled(stock == nil || (price ?? 0) <= 0 || (rate ?? 0) <= 0)
            if let message { Text(message).font(.footnote) }
        }
        .navigationTitle("Cash Acquisition")
        .onChange(of: stockID) { _ in priceText = ""; rateText = ""; message = nil }
        .alert("Close all holdings?", isPresented: $isConfirming) {
            Button("Record", role: .destructive) { save() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Every share of \(stock?.symbol ?? "this stock") in your active portfolios will be sold at \(priceText) \(currencyCode). This cannot be undone.")
        }
    }
    private func number(_ text: String) -> Decimal? {
        Decimal(string: text.replacingOccurrences(of: ",", with: "."))
    }
    private func save() {
        guard let stock, let price, let rate else { return }
        guard DataActivityCoordinator.shared.beginActivity() else {
            message = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        do {
            let count = try CashAcquisitionService().apply(to: stock, pricePerShare: price,
                exchangeRateToGBP: rate, effectiveDate: effectiveDate, in: context)
            stockID = nil
            message = "Acquisition recorded. Holdings closed: \(count)."
        } catch { message = error.localizedDescription }
    }
}
