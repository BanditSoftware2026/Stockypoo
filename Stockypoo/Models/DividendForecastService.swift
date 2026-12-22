import Foundation
import CoreData
import CryptoKit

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
    /// Declared, or worked back from the usual payment lag for estimates.
    let exDate: Date
    let sharesHeld: Decimal
    let amountPerShare: Decimal
    let currencyCode: String
    let grossAmountGBP: Decimal
    let status: DividendForecastStatus
    let frequencyDescription: String
    let historicalPaymentsUsed: Int
}

/// How a sale would change the forecast dividends from one holding.
struct SaleDividendImpact: Equatable {
    let beforeGBP: Decimal
    let afterGBP: Decimal

    var changeGBP: Decimal { afterGBP - beforeGBP }

    /// `items` must be the forecast rows for the holding being sold.
    /// Shares sold on or after the ex-date keep that dividend.
    init(items: [DividendForecastItem], selling quantity: Decimal, on saleDate: Date) {
        beforeGBP = items.reduce(.zero) { $0 + $1.grossAmountGBP }
        let lost = items
            .filter { $0.exDate > saleDate && $0.sharesHeld > .zero }
            .reduce(Decimal.zero) {
                $0 + $1.grossAmountGBP * min(quantity, $1.sharesHeld) / $1.sharesHeld
            }
        afterGBP = beforeGBP - lost
    }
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
        let shareHistory = InvestmentShareHistory()

        // The same stock is often held in several portfolios, so fetch its
        // cash events once per run.
        var eventsByStock: [NSManagedObjectID: [MarketDividendEvent]] = [:]
        func cashEvents(for stock: Stock) throws -> [MarketDividendEvent] {
            if let cached = eventsByStock[stock.objectID] { return cached }
            let request = NSFetchRequest<MarketDividendEvent>(
                entityName: "MarketDividendEvent"
            )
            request.predicate = NSPredicate(format: "stock == %@", stock)
            request.sortDescriptors = [
                NSSortDescriptor(key: "paymentDate", ascending: true)
            ]
            let events = try context.fetch(request)
                .filter { ($0.eventTypeRawValue ?? "cash").lowercased() == "cash" }
            eventsByStock[stock.objectID] = events
            return events
        }

        // Every rate is looked up as of startDate, so one lookup per currency
        // is enough. A missing rate (nil) is cached too.
        var fxCache: [String: Decimal?] = [:]
        func fxRate(for currencyCode: String) throws -> Decimal? {
            let key = MarketDataCurrencyCode.normalized(currencyCode)
            if let cached = fxCache[key] { return cached }
            let rate = try exchangeRateToGBP(for: currencyCode, on: startDate, in: context)
            fxCache[key] = .some(rate)
            return rate
        }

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

                let events = try cashEvents(for: stock)

                let announcedEvents = try events.compactMap { event -> DividendForecastItem? in
                    guard let exDate = event.exDate,
                          let paymentDate = DividendPaymentDatePolicy.paymentDate(for: event),
                          paymentDate >= startDate,
                          paymentDate <= endDate,
                          let amount = event.amountPerShare?.decimalValue,
                          amount > .zero,
                          let currency = event.currencyCode,
                          let fx = try fxRate(for: currency) else {
                        return nil
                    }

                    let shares = try shareHistory.sharesHeld(
                        by: portfolio,
                        in: stock,
                        before: exDate,
                        in: context
                    )
                    guard shares > .zero else { return nil }

                    return DividendForecastItem(
                        // Not event.id: the same event appears once per
                        // portfolio holding the stock, so it is not unique here.
                        id: stableID(
                            portfolioID: portfolioID,
                            stockID: stockID,
                            status: .announced,
                            paymentDate: paymentDate,
                            discriminator: "\(exDate.timeIntervalSince1970)|\(amount)"
                        ),
                        portfolioID: portfolioID,
                        portfolioName: portfolio.name ?? "Untitled Portfolio",
                        stockID: stockID,
                        symbol: symbol,
                        companyName: stock.companyName ?? symbol,
                        paymentDate: paymentDate,
                        exDate: exDate,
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

                guard let lastPayment = history.last?.paymentDate else { continue }

                // Don't project a payer whose last payment is far older than
                // its cadence: it has probably stopped paying, or the provider
                // history is incomplete. Announced events are unaffected.
                let daysSinceLastPayment = startDate.timeIntervalSince(lastPayment) / 86_400
                let maximumStaleDays = Double(frequency.months) * 30.4375 * 1.5
                guard daysSinceLastPayment <= maximumStaleDays else { continue }

                guard let fx = try fxRate(for: averageCurrency) else {
                    continue
                }

                let lagDays = medianPaymentLag(in: history)
                let currencyKey = MarketDataCurrencyCode.normalized(averageCurrency)

                // Step from the last real payment by whole multiples of the
                // cadence, rather than from the previous estimate, so that
                // end-of-month clamping cannot accumulate.
                var step = 1
                while let nextPaymentDate = calendar.date(
                    byAdding: .month,
                    value: frequency.months * step,
                    to: lastPayment
                ), nextPaymentDate <= endDate {
                    step += 1
                    if nextPaymentDate < startDate { continue }

                    let overlapsAnnouncement = announcedEvents.contains {
                        abs($0.paymentDate.timeIntervalSince(nextPaymentDate)) <= 45.0 * 86_400.0
                    }
                    if overlapsAnnouncement { continue }

                    let estimatedExDate = calendar.date(
                        byAdding: .day,
                        value: -(lagDays ?? 30),
                        to: nextPaymentDate
                    ) ?? nextPaymentDate

                    let shares = try shareHistory.sharesHeld(
                        by: portfolio,
                        in: stock,
                        before: estimatedExDate,
                        in: context
                    )
                    guard shares > .zero else { continue }

                    let amount = estimatedAmount(
                        for: nextPaymentDate,
                        frequency: frequency,
                        history: history,
                        currencyKey: currencyKey,
                        fallback: averageAmount
                    )

                    result.append(
                        DividendForecastItem(
                            id: stableID(
                                portfolioID: portfolioID,
                                stockID: stockID,
                                status: .estimated,
                                paymentDate: nextPaymentDate
                            ),
                            portfolioID: portfolioID,
                            portfolioName: portfolio.name ?? "Untitled Portfolio",
                            stockID: stockID,
                            symbol: symbol,
                            companyName: stock.companyName ?? symbol,
                            paymentDate: nextPaymentDate,
                            exDate: estimatedExDate,
                            sharesHeld: shares,
                            amountPerShare: amount,
                            currencyCode: averageCurrency,
                            grossAmountGBP: shares * amount * fx,
                            status: .estimated,
                            frequencyDescription: frequency.description,
                            historicalPaymentsUsed: samples.count
                        )
                    )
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

    /// Half-yearly payers often split interim and final unevenly, so prefer the
    /// payment from the same slot a year earlier. Every other cadence, and any
    /// miss, uses the supplied average.
    private func estimatedAmount(
        for paymentDate: Date,
        frequency: Frequency,
        history: [HistoricalPayment],
        currencyKey: String,
        fallback: Decimal
    ) -> Decimal {
        guard frequency == .halfYearly,
              let priorYear = calendar.date(byAdding: .year, value: -1, to: paymentDate) else {
            return fallback
        }

        let match = history
            .filter { MarketDataCurrencyCode.normalized($0.currencyCode) == currencyKey }
            .min {
                abs($0.paymentDate.timeIntervalSince(priorYear))
                    < abs($1.paymentDate.timeIntervalSince(priorYear))
            }

        guard let match,
              abs(match.paymentDate.timeIntervalSince(priorYear)) <= 45.0 * 86_400.0 else {
            return fallback
        }
        return match.amountPerShare
    }

    /// A deterministic ID, so a row keeps its identity across refreshes
    /// and SwiftUI does not rebuild the list every time the forecast reruns.
    private func stableID(
        portfolioID: UUID,
        stockID: UUID,
        status: DividendForecastStatus,
        paymentDate: Date,
        discriminator: String = ""
    ) -> UUID {
        let day = calendar.dateComponents([.year, .month, .day], from: paymentDate)
        let key = [
            portfolioID.uuidString,
            stockID.uuidString,
            status.rawValue,
            "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)",
            discriminator
        ].joined(separator: "|")

        var bytes = Array(SHA256.hash(data: Data(key.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
    }

    /// Returns nil when no usable rate exists. Genuine failures, such as a
    /// Core Data fetch error, are thrown rather than hidden.
    private func exchangeRateToGBP(
        for currencyCode: String,
        on date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal? {
        if MarketDataCurrencyCode.isPence(currencyCode) {
            return Decimal(string: "0.01")
        }

        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        guard !currency.isEmpty else { return nil }
        if currency == "GBP" { return 1 }

        do {
            return try ExchangeRateLookupService(maximumAgeInDays: 7).rate(
                from: currency,
                to: "GBP",
                on: date,
                in: context
            )
        } catch ExchangeRateLookupError.rateNotFound,
                ExchangeRateLookupError.invalidCurrencyCode {
            return nil
        }
    }
}
