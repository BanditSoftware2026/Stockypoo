import Foundation
import CoreData

enum DividendForecastStatus: String, CaseIterable {
    case announced = "Announced"
    case estimated = "Estimated"
}

struct DividendForecastItem: Identifiable {
    let id: UUID
    let portfolioID: UUID
    let portfolioName: String
    let stockID: UUID
    let symbol: String
    let companyName: String
    let paymentDate: Date
    let sharesHeld: Decimal
    let amountPerShare: Decimal
    let currencyCode: String
    let grossAmountGBP: Decimal
    let status: DividendForecastStatus
    let frequencyDescription: String
    let historicalPaymentsUsed: Int
}

enum DividendForecastError: Error, LocalizedError {
    case invalidForecastWindow

    var errorDescription: String? {
        switch self {
        case .invalidForecastWindow:
            return "The forecast end date must be after its start date."
        }
    }
}

/// Builds a read-only, rolling 12-month dividend forecast.
/// It never creates dividend ledger, tax, or cash transactions.
struct DividendForecastService {

    private enum Frequency {
        case quarterly
        case halfYearly

        var months: Int {
            switch self {
            case .quarterly: return 3
            case .halfYearly: return 6
            }
        }

        var description: String {
            switch self {
            case .quarterly: return "Quarterly"
            case .halfYearly: return "Half-yearly"
            }
        }

        var sampleCount: Int {
            switch self {
            case .quarterly: return 4
            case .halfYearly: return 2
            }
        }

        init?(paymentsPerYear: Int) {
            switch paymentsPerYear {
            case 4: self = .quarterly
            case 2: self = .halfYearly
            default: return nil
            }
        }
    }

    private struct HistoricalPayment {
        let paymentDate: Date
        let exDate: Date
        let amountPerShare: Decimal
        let currencyCode: String
        let frequency: Int?
    }

    private let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/London") ?? .current
        return value
    }()

    func forecast(
        for portfolios: [Portfolio],
        from startDate: Date = Date(),
        months: Int = 12,
        in context: NSManagedObjectContext
    ) throws -> [DividendForecastItem] {
        guard let endDate = calendar.date(byAdding: .month, value: months, to: startDate),
              endDate > startDate else {
            throw DividendForecastError.invalidForecastWindow
        }

        var result: [DividendForecastItem] = []

        for portfolio in portfolios where !portfolio.isArchived {
            let holdingsRequest = NSFetchRequest<Holding>(entityName: "Holding")
            holdingsRequest.predicate = NSPredicate(format: "portfolio == %@", portfolio)
            let holdings = try context.fetch(holdingsRequest)

            for holding in holdings {
                guard let stock = holding.stock,
                      let portfolioID = portfolio.id,
                      let stockID = stock.id,
                      let symbol = stock.symbol,
                      !symbol.isEmpty else {
                    continue
                }

                let eventRequest = NSFetchRequest<MarketDividendEvent>(
                    entityName: "MarketDividendEvent"
                )
                eventRequest.predicate = NSPredicate(format: "stock == %@", stock)
                eventRequest.sortDescriptors = [
                    NSSortDescriptor(key: "paymentDate", ascending: true)
                ]
                let events = try context.fetch(eventRequest)
                    .filter { ($0.eventTypeRawValue ?? "cash").lowercased() == "cash" }

                let announcedEvents = events.compactMap { event -> DividendForecastItem? in
                    guard let exDate = event.exDate,
                          let paymentDate = DividendPaymentDatePolicy.paymentDate(for: event),
                          paymentDate >= startDate,
                          paymentDate <= endDate,
                          let amount = event.amountPerShare?.decimalValue,
                          amount > .zero,
                          let currency = event.currencyCode,
                          let fx = exchangeRateToGBP(for: currency, on: startDate, in: context),
                          let shares = try? InvestmentShareHistory().sharesHeld(
                            by: portfolio,
                            in: stock,
                            before: exDate,
                            in: context
                          ),
                          shares > .zero else {
                        return nil
                    }

                    return DividendForecastItem(
                        id: event.id ?? UUID(),
                        portfolioID: portfolioID,
                        portfolioName: portfolio.name ?? "Untitled Portfolio",
                        stockID: stockID,
                        symbol: symbol,
                        companyName: stock.companyName ?? symbol,
                        paymentDate: paymentDate,
                        sharesHeld: shares,
                        amountPerShare: amount,
                        currencyCode: currency,
                        grossAmountGBP: shares * amount * fx,
                        status: .announced,
                        frequencyDescription: "Declared",
                        historicalPaymentsUsed: 0
                    )
                }

                result.append(contentsOf: announcedEvents)

                let history = historicalPayments(from: events, before: startDate)
                guard let frequency = inferredFrequency(from: history) else {
                    continue
                }

                let samples = Array(history.suffix(frequency.sampleCount))
                guard samples.count == frequency.sampleCount else { continue }

                // Never average dividend amounts expressed in different units.
                let sampleCurrencies = Set(
                    samples.map { MarketDataCurrencyCode.normalized($0.currencyCode) }
                )
                guard sampleCurrencies.count == 1,
                      let averageCurrency = samples.last?.currencyCode else {
                    continue
                }

                let averageAmount = samples.reduce(Decimal.zero) {
                    $0 + $1.amountPerShare
                } / Decimal(samples.count)

                guard let fx = exchangeRateToGBP(
                    for: averageCurrency,
                    on: startDate,
                    in: context
                ) else {
                    continue
                }

                let lagDays = medianPaymentLag(in: history)
                guard var nextPaymentDate = calendar.date(
                    byAdding: .month,
                    value: frequency.months,
                    to: history.last!.paymentDate
                ) else {
                    continue
                }

                while nextPaymentDate < startDate {
                    guard let next = calendar.date(
                        byAdding: .month,
                        value: frequency.months,
                        to: nextPaymentDate
                    ) else { break }
                    nextPaymentDate = next
                }

                while nextPaymentDate <= endDate {
                    let overlapsAnnouncement = announcedEvents.contains {
                        abs($0.paymentDate.timeIntervalSince(nextPaymentDate)) <= 45.0 * 86_400.0
                    }

                    if !overlapsAnnouncement {
                        let estimatedExDate = calendar.date(
                            byAdding: .day,
                            value: -(lagDays ?? 30),
                            to: nextPaymentDate
                        ) ?? nextPaymentDate

                        if let shares = try? InvestmentShareHistory().sharesHeld(
                            by: portfolio,
                            in: stock,
                            before: estimatedExDate,
                            in: context
                        ), shares > .zero {
                            result.append(
                                DividendForecastItem(
                                    id: UUID(),
                                    portfolioID: portfolioID,
                                    portfolioName: portfolio.name ?? "Untitled Portfolio",
                                    stockID: stockID,
                                    symbol: symbol,
                                    companyName: stock.companyName ?? symbol,
                                    paymentDate: nextPaymentDate,
                                    sharesHeld: shares,
                                    amountPerShare: averageAmount,
                                    currencyCode: averageCurrency,
                                    grossAmountGBP: shares * averageAmount * fx,
                                    status: .estimated,
                                    frequencyDescription: frequency.description,
                                    historicalPaymentsUsed: samples.count
                                )
                            )
                        }
                    }

                    guard let next = calendar.date(
                        byAdding: .month,
                        value: frequency.months,
                        to: nextPaymentDate
                    ) else { break }
                    nextPaymentDate = next
                }
            }
        }

        return result.sorted {
            if $0.paymentDate != $1.paymentDate {
                return $0.paymentDate < $1.paymentDate
            }
            if $0.portfolioName != $1.portfolioName {
                return $0.portfolioName < $1.portfolioName
            }
            return $0.symbol < $1.symbol
        }
    }

    private func historicalPayments(
        from events: [MarketDividendEvent],
        before date: Date
    ) -> [HistoricalPayment] {
        events.compactMap { event in
            guard let exDate = event.exDate,
                  let paymentDate = DividendPaymentDatePolicy.paymentDate(for: event),
                  paymentDate < date,
                  let amount = event.amountPerShare?.decimalValue,
                  amount > .zero,
                  let currency = event.currencyCode,
                  !currency.isEmpty else {
                return nil
            }
            // Only regular payments should establish the normal dividend
            // run-rate. Special and other classified payments remain visible
            // when announced, but are excluded from historical averages.
            if let type = (event.value(forKey: "dividendType") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !type.isEmpty,
               type.caseInsensitiveCompare("Regular") != .orderedSame {
                return nil
            }

            let frequency = (event.value(forKey: "frequency") as? NSNumber)?.intValue
            return HistoricalPayment(
                paymentDate: paymentDate,
                exDate: exDate,
                amountPerShare: amount,
                currencyCode: currency,
                frequency: frequency
            )
        }
        .sorted { $0.paymentDate < $1.paymentDate }
    }

    private func inferredFrequency(from history: [HistoricalPayment]) -> Frequency? {
        guard history.count >= 2 else { return nil }

        // Prefer the provider's explicit payments-per-year value. If it is
        // present but unsupported by this forecast model, do not guess.
        if let paymentsPerYear = history.reversed().compactMap(\.frequency).first {
            return Frequency(paymentsPerYear: paymentsPerYear)
        }

        let recentDates = history.suffix(4).map(\.paymentDate)
        let gaps = zip(recentDates, recentDates.dropFirst()).map { pair in
            pair.1.timeIntervalSince(pair.0) / 86_400
        }
        guard !gaps.isEmpty else { return nil }
        let averageGap = gaps.reduce(0, +) / Double(gaps.count)

        if history.count >= 4, (70...110).contains(averageGap) {
            return .quarterly
        }
        if (150...220).contains(averageGap) {
            return .halfYearly
        }
        return nil
    }

    private func medianPaymentLag(in history: [HistoricalPayment]) -> Int? {
        let lags = history.map {
            Int($0.paymentDate.timeIntervalSince($0.exDate) / 86_400)
        }
        .filter { (0...120).contains($0) }
        .sorted()

        guard !lags.isEmpty else { return nil }
        return lags[lags.count / 2]
    }

    private func exchangeRateToGBP(
        for currencyCode: String,
        on date: Date,
        in context: NSManagedObjectContext
    ) -> Decimal? {
        if MarketDataCurrencyCode.isPence(currencyCode) {
            return Decimal(string: "0.01")
        }

        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        guard !currency.isEmpty else { return nil }
        if currency == "GBP" { return 1 }

        return try? ExchangeRateLookupService(maximumAgeInDays: 7).rate(
            from: currency,
            to: "GBP",
            on: date,
            in: context
        )
    }
}
