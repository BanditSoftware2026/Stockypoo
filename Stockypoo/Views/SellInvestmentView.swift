import SwiftUI
import CoreData

@MainActor
struct SellInvestmentView: View {
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var portfolio: Portfolio

    @FetchRequest private var holdings: FetchedResults<Holding>

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: true)],
        predicate: NSPredicate(format: "settingsKey == %@", "default"),
        animation: .default
    ) private var simulationSettings: FetchedResults<SimulationSettings>

    @State private var selectedHoldingID: UUID?
    @State private var quantityText = "1"
    @State private var exchangeRateText = ""
    @State private var marketPrice: Decimal?
    @State private var marketPriceDate: Date?
    @State private var priceFetchError: String?
    @State private var exchangeRateDate: Date?
    @State private var isLoadingPrice = false
    @State private var priceLoadTask: Task<Void, Never>?
    /// Identifies the newest price load. Older loads must not update the screen.
    @State private var priceLoadID = UUID()
    @State private var isSelling = false
    @State private var errorMessage: String?
    @State private var showingConfirmation = false
    @State private var saleSummary = ""
    @State private var showingSaleComplete = false
    @State private var saleExplanation: Section104SaleExplanation?
    /// Kept from the sale, as the selection can change once everything is sold.
    @State private var soldAssetType: AssetType = .stock
    @State private var dividendItems: [DividendForecastItem]?

    init(portfolio: Portfolio) {
        self.portfolio = portfolio
        _holdings = FetchRequest(
            sortDescriptors: [
                NSSortDescriptor(key: "updatedAt", ascending: false)
            ],
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "portfolio == %@", portfolio),
                NSPredicate(format: "quantity > 0")
            ]),
            animation: .default
        )
    }

    private var selectedHolding: Holding? {
        holdings.first { $0.id == selectedHoldingID }
    }

    private var unitNamePlural: String {
        selectedStock?.assetType.unitNamePlural ?? "shares"
    }

    private var selectedStock: Stock? {
        selectedHolding?.stock
    }

    private var availableQuantity: Decimal {
        (selectedHolding?.quantity ?? .zero).decimalValue
    }

    private var hasTradeHistory: Bool {
        guard let stock = selectedStock else { return false }
        let request: NSFetchRequest<TradeTransaction> = TradeTransaction.fetchRequest()
        request.predicate = NSPredicate(
            format: "portfolio == %@ AND stock == %@ AND statusRawValue == %@",
            portfolio,
            stock,
            TransactionStatus.completed.rawValue
        )
        return ((try? context.count(for: request)) ?? 0) > 0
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
        (simulationSettings.first?.sellCommissionRate ?? NSDecimalNumber(string: "0.005")).decimalValue
    }

    private var banditFeeGBP: Decimal {
        (grossValueGBP ?? .zero) * banditFeeRate
    }

    private var netProceedsGBP: Decimal {
        (grossValueGBP ?? .zero) - banditFeeGBP
    }

    /// What-if using the same UK share matching the recorded sale will use, so the
    /// preview agrees with the result. Nothing is saved.
    private var taxPreview: Section104SaleExplanation? {
        guard let stock = selectedStock,
              let quantity,
              quantity > .zero,
              grossValueGBP != nil else { return nil }
        return try? Section104GainCalculator().previewSale(
            for: stock,
            quantity: quantity,
            netProceedsGBP: netProceedsGBP,
            in: context
        )
    }

    private var taxEstimate: SaleTaxEstimate? {
        guard let stock = selectedStock,
              let quantity,
              quantity > .zero,
              quantity <= availableQuantity,
              grossValueGBP != nil else { return nil }
        return try? RealisedGainLossProcessingService().estimateTax(
            forSaleOf: quantity,
            of: stock,
            netProceedsGBP: netProceedsGBP,
            in: context
        )
    }

    private var dividendImpact: SaleDividendImpact? {
        guard let dividendItems,
              let quantity,
              quantity > .zero,
              quantity <= availableQuantity else { return nil }
        return SaleDividendImpact(items: dividendItems, selling: quantity, on: Date())
    }

    /// Kept in state so the forecast is not rebuilt on every keystroke.
    private func loadDividendForecast() {
        guard let stockID = selectedStock?.id else {
            dividendItems = nil
            return
        }
        dividendItems = try? DividendForecastService()
            .forecast(for: [portfolio], in: context)
            .filter { $0.stockID == stockID }
    }

    private var canSell: Bool {
        !portfolio.isArchived
            && !isLoadingPrice
            && !isSelling
            && selectedHolding != nil
            && hasTradeHistory
            && marketPrice != nil
            && marketPriceDate != nil
            && (quantity ?? .zero) > .zero
            && (quantity ?? .zero) <= availableQuantity
            && (exchangeRate ?? .zero) > .zero
    }

    var body: some View {
        Form {
            portfolioSection
            investmentSection
            priceSection
            quantitySection
            proceedsSection

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle("Sell Investment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Sell") {
                    showingConfirmation = true
                }
                .disabled(!canSell)
            }
        }
        .task(id: "\(selectedHoldingID?.uuidString ?? "")-\(isLoadingPrice)") {
            loadDividendForecast()
        }
        .onAppear {
            if selectedHoldingID == nil {
                selectedHoldingID = holdings.first?.id
            }
        }
        .onChange(of: selectedHoldingID) { _ in
            marketPrice = nil
            marketPriceDate = nil
            exchangeRateText = ""
            quantityText = "1"
            errorMessage = nil
            loadMarketPrice()
        }
        .alert(
            "Confirm simulated sale?",
            isPresented: $showingConfirmation
        ) {
            Button("Sell Investment", role: .destructive) {
                completeSale()
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Sell \(quantityText) \(selectedStock?.symbol ?? "units") for \(netProceedsGBP.formatted(.currency(code: CurrencyCode.gbp))) after the \(banditFeeRate.formatted(.percent)) Bandit Bank fee and before any capital gains tax.")
        }
        .sheet(isPresented: $showingSaleComplete, onDismiss: { dismiss() }) {
            SaleCompleteView(
                summary: saleSummary,
                explanation: saleExplanation,
                assetType: soldAssetType
            )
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
            if holdings.isEmpty {
                Text("There are no holdings available to sell.")
                    .foregroundColor(.secondary)
            } else {
                Picker("Investment", selection: $selectedHoldingID) {
                    Text("Select an investment").tag(UUID?.none)
                    ForEach(holdings, id: \.objectID) { holding in
                        let stock = holding.stock
                        Text("\(stock?.companyName ?? stock?.symbol ?? "Investment") (\(stock?.symbol ?? "—"))")
                            .tag(holding.id as UUID?)
                    }
                }
                if selectedStock != nil {
                    LabeledContent("\(unitNamePlural.capitalized) held", value: availableQuantity.formattedQuantity())
                    LabeledContent("Average cost", value: ((selectedHolding?.averageCostPerShareGBP ?? .zero).decimalValue).formattedPrice(currencyCode: CurrencyCode.gbp))
                    if hasTradeHistory {
                        Text("Only \(unitNamePlural) currently recorded in this portfolio can be sold.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("This opening holding has no completed trade history. It must be recorded in the transaction ledger before it can be sold.")
                            .font(.footnote)
                            .foregroundColor(.orange)
                    }
                }
            }
        } header: {
            Text("Holding")
        }
    }

    private var priceSection: some View {
        Section {
            if isLoadingPrice {
                HStack {
                    ProgressView()
                    Text("Loading latest market price…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else if let marketPrice, let stock = selectedStock {
                LabeledContent(
                    "Latest closing price",
                    value: MarketDataCurrencyCode.isPence(stock.currencyCode ?? "")
                        ? "\(marketPrice.formatted())p"
                        : marketPrice.formattedPrice(currencyCode: stock.currencyCode ?? CurrencyCode.gbp)
                )
                if let marketPriceDate {
                    LabeledContent(
                        "Price date",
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
               MarketDataCurrencyCode.isPence(stock.currencyCode ?? "") {
                LabeledContent("Currency conversion", value: "0.010000 (GBP per GBX)")
            } else if let stock = selectedStock,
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
                Text("Enter how many pounds one unit of the trading currency is worth. The rate is saved with the simulated sale.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if selectedStock != nil {
                LabeledContent("Currency conversion", value: "1.000000 (GBP)")
            }
        } header: {
            Text("Market price")
        } footer: {
            Text("Stockypoo uses the latest available daily closing price, not a live intraday quote.")
        }
    }

    private var quantitySection: some View {
        Section {
            TextField("Number of \(selectedStock?.assetType.unitNamePlural ?? "shares or units")", text: $quantityText)
                .keyboardType(.decimalPad)
            if let quantity, quantity > availableQuantity {
                Text("You cannot sell more than the \(availableQuantity.formattedQuantity()) \(unitNamePlural) held.")
                    .font(.footnote)
                    .foregroundColor(.red)
            }
            Button("Sell all \(unitNamePlural)") {
                quantityText = NSDecimalNumber(decimal: availableQuantity).stringValue
            }
            .disabled(availableQuantity <= .zero)
        } header: {
            Text("Quantity to sell")
        }
    }

    private var proceedsSection: some View {
        Section {
            LabeledContent(
                "Sale value",
                value: (grossValueGBP ?? .zero).formatted(.currency(code: CurrencyCode.gbp))
            )
            LabeledContent(
                "Bandit Bank fee (\(banditFeeRate.formatted(.percent)))",
                value: banditFeeGBP.formatted(.currency(code: CurrencyCode.gbp))
            )
            LabeledContent(
                "Net proceeds before CGT",
                value: netProceedsGBP.formatted(.currency(code: CurrencyCode.gbp))
            )
            .fontWeight(.semibold)

            if let taxPreview {
                LabeledContent(
                    "Estimated gain / loss",
                    value: taxPreview.gainGBP.formatted(.currency(code: CurrencyCode.gbp))
                )
                if let taxEstimate {
                    let tax = taxEstimate.estimatedTaxGBP
                    LabeledContent(
                        tax < .zero ? "Estimated tax refund" : "Estimated capital gains tax",
                        value: abs(tax).formatted(.currency(code: CurrencyCode.gbp))
                    )
                }
                DisclosureGroup("How the cost is worked out") {
                    Section104BreakdownRows(
                        explanation: taxPreview,
                        assetType: selectedStock?.assetType ?? .stock
                    )
                }
            }
            if let dividendImpact {
                LabeledContent(
                    "Forecast dividends, next 12 months",
                    value: "\(dividendImpact.beforeGBP.formatted(.currency(code: CurrencyCode.gbp))) → \(dividendImpact.afterGBP.formatted(.currency(code: CurrencyCode.gbp)))"
                )
                LabeledContent(
                    "Change in forecast dividends",
                    value: dividendImpact.changeGBP.formatted(.currency(code: CurrencyCode.gbp))
                )
            }
        } header: {
            Text("Sale estimate")
        } footer: {
            Text("Cost is worked out with UK matching rules across all your portfolios, so it can differ from this portfolio's average cost. Estimates are as of today: buying this investment again within 30 days can change them.")
        }
    }

    private var outdatedPriceWarning: String? {
        guard let marketPriceDate,
              ExpectedClosingDate.isOutdated(
                  marketPriceDate,
                  forTradeOn: Date(),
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
                let isOutdated = latestStoredPrice(for: stock)?.tradingDate.map {
                    ExpectedClosingDate.isOutdated(
                        $0,
                        forTradeOn: Date(),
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

                        let endDate = Date()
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
                        guard latestStoredPrice(for: stock) != nil else {
                            throw error
                        }
                        priceFetchError = error.localizedDescription
                    }
                }

                guard let price = latestStoredPrice(for: stock),
                      let close = price.closePrice?.decimalValue,
                      let date = price.tradingDate else {
                    throw MarketPriceLoadError.noPrice
                }

                marketPrice = close
                marketPriceDate = date

                if MarketDataCurrencyCode.isPence(stock.currencyCode ?? "") {
                    exchangeRateText = "0.01"
                } else if MarketDataCurrencyCode.normalized(stock.currencyCode ?? CurrencyCode.gbp) != CurrencyCode.gbp {
                    let baseCurrency = ExchangeRateLookupService.fxCurrencyCode(for: stock.currencyCode ?? CurrencyCode.usd)
                    let lookupService = ExchangeRateLookupService()

                    if let storedRate = try? lookupService.datedRate(
                        from: baseCurrency,
                        to: CurrencyCode.gbp,
                        on: date,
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

    private func latestStoredPrice(for stock: Stock) -> DailyPriceBar? {
        let request: NSFetchRequest<DailyPriceBar> = DailyPriceBar.fetchRequest()
        request.fetchLimit = 1
        request.sortDescriptors = [
            NSSortDescriptor(key: "tradingDate", ascending: false)
        ]
        request.predicate = NSPredicate(format: "stock == %@", stock)
        return try? context.fetch(request).first
    }

    private func completeSale() {
        guard let stock = selectedStock,
              let quantity,
              let marketPrice,
              let exchangeRate,
              let marketPriceDate else {
            errorMessage = "Check the holding, quantity, market price and currency conversion."
            return
        }

        guard DataActivityCoordinator.shared.beginActivity() else {
            errorMessage = DataActivityCoordinator.clearingMessage
            return
        }
        defer { DataActivityCoordinator.shared.endActivity() }
        isSelling = true
        do {
            let result = try InvestmentSaleService().sell(
                stock: stock,
                from: portfolio,
                quantity: quantity,
                pricePerShare: marketPrice,
                exchangeRateToGBP: exchangeRate,
                marketPriceAsOf: marketPriceDate,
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

            saleSummary = "Sold \(quantityText) \(stock.symbol ?? "units"). Net cash credited \(result.netProceedsGBP.formatted(.currency(code: CurrencyCode.gbp))), after a Bandit Bank fee of \(result.banditFeeGBP.formatted(.currency(code: CurrencyCode.gbp))) and capital gains tax deducted / refunded of \((result.transaction.capitalGainsTaxPaidGBP ?? .zero).decimalValue.formatted(.currency(code: CurrencyCode.gbp))). Realised gain / loss: \(result.realisedSale.realisedGainLossGBP.formatted(.currency(code: CurrencyCode.gbp)))."
            saleExplanation = result.taxExplanation
            soldAssetType = stock.assetType
            showingSaleComplete = true
        } catch {
            context.rollback()
            errorMessage = error.localizedDescription
        }
        isSelling = false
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



/// One row per matching rule used for a sale, in plain English.
struct Section104BreakdownRows: View {
    let explanation: Section104SaleExplanation
    let assetType: AssetType

    var body: some View {
        ForEach(explanation.lines) { line in
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(line.rule.title)
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(line.costGBP.formatted(.currency(code: CurrencyCode.gbp)))
                }
                Text("\(Self.shares(line.quantity)) \(assetType.unitNamePlural) at \(line.costPerShareGBP.formattedPrice(currencyCode: CurrencyCode.gbp)) each. \(line.rule.explanation(for: assetType))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        }
    }

    private static func shares(_ quantity: Decimal) -> String {
        quantity.formattedQuantity()
    }
}

/// Shown after a sale is recorded: the cash summary, then how the gain was calculated.
struct SaleCompleteView: View {
    @Environment(\.dismiss) private var dismiss

    let summary: String
    let explanation: Section104SaleExplanation?
    let assetType: AssetType

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(summary)
                }

                if let explanation {
                    Section {
                        LabeledContent(
                            "Net proceeds",
                            value: explanation.netProceedsGBP.formatted(.currency(code: CurrencyCode.gbp))
                        )
                        LabeledContent(
                            "Cost of \(assetType.unitNamePlural) sold",
                            value: explanation.allowableCostGBP.formatted(.currency(code: CurrencyCode.gbp))
                        )
                        LabeledContent(
                            "Gain / loss",
                            value: explanation.gainGBP.formatted(.currency(code: CurrencyCode.gbp))
                        )
                        .fontWeight(.semibold)
                    } header: {
                        Text("How the gain was calculated")
                    }

                    Section {
                        Section104BreakdownRows(explanation: explanation, assetType: assetType)
                    } header: {
                        Text("How the cost was matched")
                    } footer: {
                        Text("UK matching rules treat all your portfolios as one owner. Tax rates and the annual exemption are simplified simulation settings.")
                    }
                }
            }
            .navigationTitle("Sale complete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
