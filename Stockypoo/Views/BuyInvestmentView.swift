import SwiftUI
import CoreData

@MainActor

struct BuyInvestmentView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var portfolio: Portfolio

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "companyName", ascending: true)],
        predicate: NSPredicate(format: "isActive == YES"),
        animation: .default
    ) private var stocks: FetchedResults<Stock>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)],
        predicate: NSPredicate(format: "settingsKey == %@", "default"),
        animation: .default
    ) private var simulationSettings: FetchedResults<SimulationSettings>

    @State private var selectedStockID: UUID?
    @State private var quantityText = "1"
    @State private var exchangeRateText = ""
    @State private var marketPrice: Decimal?
    @State private var marketPriceText = ""
    @State private var marketPriceDate: Date?
    @State private var priceFetchError: String?
    @State private var exchangeRateDate: Date?
    @State private var purchaseDate = Date()
    @State private var isLoadingPrice = false
    @State private var priceLoadTask: Task<Void, Never>?
    /// Identifies the newest price load. Older loads must not update the screen.
    @State private var priceLoadID = UUID()
    @State private var isPurchasing = false
    @State private var errorMessage: String?
    @State private var showingConfirmation = false
    @State private var purchaseSummary = ""
    @State private var showingPurchaseComplete = false

    private var selectedStock: Stock? {
        stocks.first { $0.id == selectedStockID }
    }

    private var quantity: Decimal? {
        Decimal(
            string: quantityText.trimmingCharacters(in: .whitespacesAndNewlines),
            locale: Locale(identifier: "en_GB")
        )
    }

    private var exchangeRate: Decimal? {
        guard let stock = selectedStock else { return nil }
        let currencyCode = stock.currencyCode ?? CurrencyCode.gbp
        if MarketDataCurrencyCode.isPence(currencyCode) {
            return Decimal(string: "0.01")!
        }
        if MarketDataCurrencyCode.normalized(currencyCode) == CurrencyCode.gbp { return 1 }
        return Decimal(
            string: exchangeRateText.trimmingCharacters(in: .whitespacesAndNewlines),
            locale: Locale(identifier: "en_GB")
        )
    }

    private var grossValueGBP: Decimal? {
        guard let quantity, quantity > .zero,
              let marketPrice, let exchangeRate, exchangeRate > .zero else {
            return nil
        }
        return quantity * marketPrice * exchangeRate
    }

    private var banditFeeRate: Decimal {
        (simulationSettings.first?.buyCommissionRate ?? NSDecimalNumber(string: "0.005")).decimalValue
    }

    private var banditFeeGBP: Decimal {
        (grossValueGBP ?? .zero) * banditFeeRate
    }

    private var totalCostGBP: Decimal {
        (grossValueGBP ?? .zero) + banditFeeGBP
    }

    private var canPurchase: Bool {
        !portfolio.isArchived
            && !isLoadingPrice
            && !isPurchasing
            && selectedStock != nil
            && marketPrice != nil
            && marketPriceDate != nil
            && purchaseDate <= Date()
            && (quantity ?? .zero) > .zero
            && (exchangeRate ?? .zero) > .zero
            && totalCostGBP <= portfolio.availableCashGBP
    }

    var body: some View {
        Form {
            portfolioSection
            investmentSection
            purchaseDateSection
            priceSection
            quantitySection
            costSection

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle("Buy Investment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Buy") {
                    showingConfirmation = true
                }
                .disabled(!canPurchase)
            }
        }
        .onAppear {
            if selectedStockID == nil {
                selectedStockID = stocks.first?.id
                loadMarketPrice()
            }
        }
        .onChange(of: selectedStockID) { _ in
            marketPrice = nil
            marketPriceText = ""
            marketPriceDate = nil
            exchangeRateText = ""
            errorMessage = nil
            loadMarketPrice()
        }
        .onChange(of: purchaseDate) { _ in
            marketPrice = nil
            marketPriceText = ""
            marketPriceDate = nil
            exchangeRateText = ""
            errorMessage = nil
            loadMarketPrice(forceRefresh: true)
        }
        .alert(
            "Confirm simulated purchase?",
            isPresented: $showingConfirmation
        ) {
            Button("Buy Investment") {
                completePurchase()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Buy \(quantityText) of \(selectedStock?.symbol ?? "this investment") for \(totalCostGBP.formatted(.currency(code: CurrencyCode.gbp))), including the \(banditFeeRate.formatted(.percent)) Bandit Bank fee.")
        }
        .alert("Purchase complete", isPresented: $showingPurchaseComplete) {
            Button("OK") { dismiss() }
        } message: {
            Text(purchaseSummary)
        }
    }

    private var portfolioSection: some View {
        Section {

            LabeledContent("Name", value: portfolio.name ?? "Portfolio")
            LabeledContent(
                "Available cash",
                value: portfolio.availableCashGBP.formatted(.currency(code: CurrencyCode.gbp))
            )
        
        } header: {
            Text("Portfolio")
        }
    }

    private var investmentSection: some View {
        Section {

            if stocks.isEmpty {
                Text("There are no investments in your Stock Catalogue yet.")
                    .foregroundColor(.secondary)
            } else {
                Picker("Investment", selection: $selectedStockID) {
                    Text("Select an investment").tag(UUID?.none)
                    ForEach(stocks, id: \.objectID) { stock in
                        Text("\(stock.companyName ?? stock.symbol ?? "Investment") (\(stock.symbol ?? "—"))")
                            .tag(stock.id as UUID?)
                    }
                }
            }
        
        } header: {
            Text("Investment")
        }
    }

    private var purchaseDateSection: some View {
        Section {
            DatePicker(
                "Purchase date",
                selection: $purchaseDate,
                in: Calendar.current.startOfDay(for: portfolio.startDate ?? .distantPast)...Calendar.current.startOfDay(for: Date()),
                displayedComponents: .date
            )
        } header: {
            Text("Execution date")
        } footer: {
            Text("Choose a date on or after the portfolio start date. Stockypoo will use the latest available closing price on or before that date.")
        }
    }

    private var priceSection: some View {
        Section {

            if isLoadingPrice {
                HStack {
                    ProgressView()
                    Text("Loading historical closing price…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else if marketPriceDate != nil, let stock = selectedStock {
                TextField(
                    MarketDataCurrencyCode.isPence(stock.currencyCode ?? "")
                        ? "Purchase price per \(stock.assetType.unitName) (pence)"
                        : "Purchase price per \(stock.assetType.unitName) (\(stock.currencyCode ?? CurrencyCode.gbp))",
                    text: $marketPriceText
                )
                .keyboardType(.decimalPad)
                .onChange(of: marketPriceText) { newValue in
                    marketPrice = Decimal(
                        string: newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                        locale: Locale(identifier: "en_GB")
                    )
                }
                if let marketPriceDate {
                    LabeledContent(
                        "Historical closing price date",
                        value: marketPriceDate.formatted(date: .abbreviated, time: .omitted)
                    )
                }
                if let warning = outdatedPriceWarning {
                    Text(warning)
                        .font(.caption)
                        .foregroundColor(.orange)
                }
                Button("Refresh market price") {
                    loadMarketPrice(forceRefresh: true)
                }
                .disabled(isLoadingPrice)
            } else {
                Text("No market price is available yet.")
                    .foregroundColor(.secondary)
                Button("Load market price") {
                    loadMarketPrice(forceRefresh: true)
                }
                .disabled(selectedStock == nil || isLoadingPrice)
            }

            if let stock = selectedStock,
               !MarketDataCurrencyCode.isPence(stock.currencyCode ?? ""),
               MarketDataCurrencyCode.normalized(stock.currencyCode ?? CurrencyCode.gbp) != CurrencyCode.gbp {
                if stock.currencyCode == CurrencyCode.usdt {
                    Text("USDT is converted at the US dollar rate, assuming 1 USDT = 1 USD.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                TextField("GBP per 1 \(stock.currencyCode ?? "foreign currency")", text: $exchangeRateText)
                    .keyboardType(.decimalPad)
                if let exchangeRateDate {
                    LabeledContent(
                        "Exchange rate date",
                        value: exchangeRateDate.formatted(date: .abbreviated, time: .omitted)
                    )
                }
                Text("Enter the conversion rate: how many pounds one unit of the trading currency is worth. This rate will be saved with the simulated purchase.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if selectedStock != nil {
                LabeledContent("Currency conversion", value: "1.000000 (GBP)")
            }
        
        } header: {
            Text("Market price")
        } footer: {
            Text("The price is prefilled from the latest available daily close on or before the selected purchase date. You can adjust it manually.")
        }
    }

    private var quantitySection: some View {
        Section {

            TextField("Number of \(selectedStock?.assetType.unitNamePlural ?? "shares or units")", text: $quantityText)
                .keyboardType(.decimalPad)
        
        } header: {
            Text("Quantity")
        }
    }

    private var costSection: some View {
        Section {

            LabeledContent(
                "Investment value",
                value: (grossValueGBP ?? .zero).formatted(.currency(code: CurrencyCode.gbp))
            )
            LabeledContent(
                "Bandit Bank fee (\(banditFeeRate.formatted(.percent)))",
                value: banditFeeGBP.formatted(.currency(code: CurrencyCode.gbp))
            )
            LabeledContent(
                "Total cost",
                value: totalCostGBP.formatted(.currency(code: CurrencyCode.gbp))
            )
            .fontWeight(.semibold)

            if totalCostGBP > portfolio.availableCashGBP, grossValueGBP != nil {
                Text("This purchase exceeds the portfolio's available cash.")
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        
        } header: {
            Text("Purchase estimate")
        }
    }

    private var outdatedPriceWarning: String? {
        guard let marketPriceDate,
              ExpectedClosingDate.isOutdated(
                  marketPriceDate,
                  forTradeOn: purchaseDate,
                  tradesEveryDay: selectedStock?.londonStrategicEdgeMarket == .crypto
              ) else {
            return nil
        }
        let date = marketPriceDate.formatted(date: .abbreviated, time: .omitted)
        let reason = priceFetchError.map { " The refresh failed: \($0)" } ?? ""
        return "This price is from \(date) and may be out of date. Check it before trading." + reason
    }

    
    private func loadMarketPrice(forceRefresh: Bool = false) {
        priceLoadTask?.cancel()
        let loadID = UUID()
        priceLoadID = loadID

        guard let stock = selectedStock else {
            isLoadingPrice = false
            return
        }

        isLoadingPrice = true
        errorMessage = nil
        priceFetchError = nil
        exchangeRateDate = nil

        let tradeDate = purchaseDate

        priceLoadTask = Task { @MainActor in
            // A newer load may have started before this one got to run.
            guard loadID == priceLoadID else { return }
            guard DataActivityCoordinator.shared.beginActivity() else {
                isLoadingPrice = false
                return
            }
            defer {
                DataActivityCoordinator.shared.endActivity()
                if loadID == priceLoadID { isLoadingPrice = false }
            }

            do {
                let isOutdated = latestStoredPrice(
                    for: stock,
                    onOrBefore: tradeDate
                )?.tradingDate.map {
                    ExpectedClosingDate.isOutdated(
                        $0,
                        forTradeOn: tradeDate,
                        tradesEveryDay: stock.londonStrategicEdgeMarket == .crypto
                    )
                } ?? true

                if forceRefresh || isOutdated {
                    do {
                        guard stock.londonStrategicEdgeMarket != nil else {
                            throw MarketPriceLoadError.unsupportedMarket
                        }
                        guard let apiKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
                              !apiKey.isEmpty else {
                            throw MarketPriceLoadError.missingCredential
                        }
                        let provider = LondonStrategicEdgeProvider(apiKey: apiKey)

                        let endDate = tradeDate
                        let startDate = Calendar.current.date(
                            byAdding: .day,
                            value: -30,
                            to: endDate
                        ) ?? endDate

                        _ = try await MarketDataSyncService().synchronise(
                            stock: stock,
                            from: startDate,
                            through: endDate,
                            using: provider,
                            in: context
                        )
                        guard loadID == priceLoadID else { return }
                    } catch {
                        guard loadID == priceLoadID else { return }
                        // Fall back to a stored price, with a visible warning.
                        guard latestStoredPrice(for: stock, onOrBefore: tradeDate) != nil else {
                            throw error
                        }
                        priceFetchError = error.localizedDescription
                    }
                }

                guard let price = latestStoredPrice(for: stock, onOrBefore: tradeDate),
                      let close = price.closePrice?.decimalValue,
                      let tradingDate = price.tradingDate else {
                    throw MarketPriceLoadError.noPrice
                }

                marketPrice = close
                marketPriceText = NSDecimalNumber(decimal: close).stringValue
                marketPriceDate = tradingDate

                if MarketDataCurrencyCode.isPence(stock.currencyCode ?? "") {
                    exchangeRateText = "0.01"
                } else if MarketDataCurrencyCode.normalized(stock.currencyCode ?? CurrencyCode.gbp) != CurrencyCode.gbp,
                          let date = price.tradingDate {
                    let baseCurrency = ExchangeRateLookupService.fxCurrencyCode(for: stock.currencyCode ?? CurrencyCode.usd)
                    let lookupService = ExchangeRateLookupService()
                    let lookupDate = Calendar.current.isDateInToday(tradeDate) ? Date() : date

                    if let storedRate = try? lookupService.datedRate(
                        from: baseCurrency,
                        to: CurrencyCode.gbp,
                        on: lookupDate,
                        in: context
                    ) {
                        exchangeRateText = NSDecimalNumber(decimal: storedRate.rate).stringValue
                        exchangeRateDate = storedRate.rateDate
                    } else {
                        try await ExchangeRatePreparationService().prepareRates(
                            for: Set([
                                HistoricalExchangeRateRequest(
                                    currencyCode: baseCurrency,
                                    date: date
                                )
                            ]),
                            in: context
                        )
                        guard loadID == priceLoadID else { return }

                        guard let preparedRate = try? lookupService.datedRate(
                            from: baseCurrency,
                            to: CurrencyCode.gbp,
                            on: date,
                            in: context
                        ) else {
                            throw ExchangeRateLookupError.rateNotFound(
                                baseCurrency: baseCurrency,
                                quoteCurrency: CurrencyCode.gbp,
                                onOrBefore: date
                            )
                        }

                        exchangeRateText = NSDecimalNumber(decimal: preparedRate.rate).stringValue
                        exchangeRateDate = preparedRate.rateDate
                    }
                }
            } catch {
                guard loadID == priceLoadID else { return }
                errorMessage = error.localizedDescription
            }
        }
    }


    private func latestStoredPrice(for stock: Stock, onOrBefore date: Date) -> DailyPriceBar? {
        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.fetchLimit = 1
        request.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: false)
        ]
        let dayAfterSelection = Calendar.current.date(
            byAdding: .day,
            value: 1,
            to: date
        ) ?? date
        request.predicate = NSPredicate(
            format: "stock == %@ AND tradingDate < %@",
            stock,
            dayAfterSelection as NSDate
        )
        return try? context.fetch(request).first
    }

    private func completePurchase() {
        guard let stock = selectedStock,
              let quantity,
              let marketPrice,
              let exchangeRate,
              let marketPriceDate else {
            errorMessage = "Check the investment, quantity, purchase price and currency conversion."
            return
        }

        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isPurchasing = true
        do {
            let result = try InvestmentPurchaseService().purchase(
                stock: stock,
                for: portfolio,
                quantity: quantity,
                pricePerShare: marketPrice,
                exchangeRateToGBP: exchangeRate,
                marketPriceAsOf: marketPriceDate,
                executedAt: purchaseDate,
                in: context
            )

            if MarketDataCurrencyCode.normalized(stock.currencyCode ?? CurrencyCode.gbp) != CurrencyCode.gbp {
                let rateDay = exchangeRateDate ?? marketPriceDate
                let rateRequest: NSFetchRequest<ExchangeRate> = ExchangeRate.fetchRequest()
                rateRequest.fetchLimit = 1
                rateRequest.predicate = NSPredicate(
                    format: "rateDate == %@ AND baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@",
                    rateDay as NSDate,
                    ExchangeRateLookupService.fxCurrencyCode(for: stock.currencyCode ?? CurrencyCode.usd),
                    CurrencyCode.gbp
                )
                if try context.fetch(rateRequest).isEmpty {
                    _ = ExchangeRate(
                        context: context,
                        rateDate: rateDay,
                        baseCurrencyCode: ExchangeRateLookupService.fxCurrencyCode(for: stock.currencyCode ?? CurrencyCode.usd),
                        quoteCurrencyCode: CurrencyCode.gbp,
                        rate: exchangeRate,
                        sourceIdentifier: "user-entered"
                    )
                    try? context.save()
                }
            }

            purchaseSummary = "Bought \(quantityText) \(stock.symbol ?? "units") dated \(purchaseDate.formatted(date: .abbreviated, time: .omitted)). Total cost \(result.totalCostGBP.formatted(.currency(code: CurrencyCode.gbp))), including a Bandit Bank fee of \(result.banditFeeGBP.formatted(.currency(code: CurrencyCode.gbp)))."
            showingPurchaseComplete = true
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
        isPurchasing = false
    }
}

private enum MarketPriceLoadError: Error, LocalizedError {
    case noPrice
    case missingCredential
    case unsupportedMarket

    var errorDescription: String? {
        switch self {
        case .noPrice:
            return "The selected market-data provider did not provide a recent daily closing price for this investment."
        case .missingCredential:
            return "Add a London Strategic Edge API key in Provider Settings before loading market prices."
        case .unsupportedMarket:
            return "This investment has no London Strategic Edge market, so its price cannot be fetched."
        }
    }
}
