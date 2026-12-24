import Foundation
import CoreData
import OSLog

private let exchangeRateLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
    category: "ExchangeRatePreparation"
)

enum ExchangeRateLookupError: Error, LocalizedError, Equatable {
    case invalidCurrencyCode(String)
    case rateNotFound(baseCurrency: String, quoteCurrency: String, onOrBefore: Date)

    var errorDescription: String? {
        switch self {
        case let .invalidCurrencyCode(code):
            return "“\(code)” is not a valid currency code. Enter a three-letter currency code, such as GBP or USD."

        case let .rateNotFound(baseCurrency, quoteCurrency, date):
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.timeZone = ExchangeRateLookupService.calendar.timeZone
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            let formattedDate = formatter.string(from: date)
            return "No exchange rate was found for \(baseCurrency)/\(quoteCurrency) within the permitted lookback ending \(formattedDate)."
        }
    }
}

/// Finds a recorded conversion rate using the convention:
/// 1 unit of base currency = rate units of quote currency.
///
/// If only the reverse pair is stored, the reciprocal is returned.
/// Rates are matched by UTC calendar day and must be no more than
/// seven days older than the requested date by default.
struct ExchangeRateLookupService {

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    let maximumAgeInDays: Int

    init(maximumAgeInDays: Int = 7) {
        self.maximumAgeInDays = max(0, maximumAgeInDays)
    }

    func rate(
        from baseCurrencyCode: String,
        to quoteCurrencyCode: String,
        on date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {
        try datedRate(
            from: baseCurrencyCode,
            to: quoteCurrencyCode,
            on: date,
            in: context
        ).rate
    }

    /// The rate together with the day it was recorded for.
    func datedRate(
        from baseCurrencyCode: String,
        to quoteCurrencyCode: String,
        on date: Date,
        in context: NSManagedObjectContext
    ) throws -> (rate: Decimal, rateDate: Date) {

        let base = baseCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let quote = quoteCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        guard base.count == 3, quote.count == 3 else {
            throw ExchangeRateLookupError.invalidCurrencyCode(
                base.count == 3 ? quote : base
            )
        }

        if base == quote {
            return (1, date)
        }

        return try context.performAndWait {
            let requestedDay = Self.calendar.startOfDay(for: date)
            guard let dayAfterRequested = Self.calendar.date(byAdding: .day, value: 1, to: requestedDay),
                  let earliestAllowedDay = Self.calendar.date(
                    byAdding: .day,
                    value: -maximumAgeInDays,
                    to: requestedDay
                  )
            else {
                throw ExchangeRateLookupError.rateNotFound(
                    baseCurrency: base,
                    quoteCurrency: quote,
                    onOrBefore: requestedDay
                )
            }

            let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
            request.predicate = NSPredicate(
                format: "rateDate >= %@ AND rateDate < %@",
                earliestAllowedDay as NSDate,
                dayAfterRequested as NSDate
            )
            request.sortDescriptors = [
                NSSortDescriptor(key: "rateDate", ascending: false)
            ]
            request.fetchBatchSize = 20

            // Filter invalid values and normalise legacy currency codes before
            // selecting the newest available day.
            let storedRates = try context.fetch(request).filter { storedRate in
                guard
                    let value = storedRate.rate?.decimalValue,
                    value > .zero,
                    let storedBase = storedRate.baseCurrencyCode?
                        .trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                    let storedQuote = storedRate.quoteCurrencyCode?
                        .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                else {
                    return false
                }
                return (storedBase == base && storedQuote == quote)
                    || (storedBase == quote && storedQuote == base)
            }

            guard let newestDate = storedRates.first?.rateDate else {
                throw ExchangeRateLookupError.rateNotFound(
                    baseCurrency: base,
                    quoteCurrency: quote,
                    onOrBefore: requestedDay
                )
            }

            let newestDay = Self.calendar.startOfDay(for: newestDate)
            let ratesOnNewestDay = storedRates.filter {
                guard let rateDate = $0.rateDate else { return false }
                return Self.calendar.startOfDay(for: rateDate) == newestDay
            }

            // Prefer the direct pair when both directions exist on the newest
            // valid-rate day, independent of fetch ordering.
            for storedRate in ratesOnNewestDay {
                let storedBase = storedRate.baseCurrencyCode?
                    .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let storedQuote = storedRate.quoteCurrencyCode?
                    .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard storedBase == base, storedQuote == quote,
                      let value = storedRate.rate?.decimalValue else {
                    continue
                }
                return (value, newestDate)
            }

            for storedRate in ratesOnNewestDay {
                let storedBase = storedRate.baseCurrencyCode?
                    .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                let storedQuote = storedRate.quoteCurrencyCode?
                    .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard storedBase == quote, storedQuote == base,
                      let value = storedRate.rate?.decimalValue else {
                    continue
                }
                return (1 / value, newestDate)
            }

            throw ExchangeRateLookupError.rateNotFound(
                baseCurrency: base,
                quoteCurrency: quote,
                onOrBefore: requestedDay
            )
        }
    }
}


/// Fetches only the FX rates needed by the supplied portfolios and stores
/// them locally before the synchronous valuation service runs.
struct ExchangeRatePreparationService {

    private struct RequiredRate: Hashable {
        let currencyCode: String
    }

    func prepareRates(
        for portfolios: [Portfolio],
        asOf date: Date,
        in context: NSManagedObjectContext
    ) async {
        guard !portfolios.isEmpty else { return }

        let requiredRates: [RequiredRate]
        do {
            requiredRates = try await context.perform {
                var currencies = Set<String>()

                for portfolio in portfolios {
                    let holdingsRequest = NSFetchRequest<Holding>(entityName: "Holding")
                    holdingsRequest.predicate = NSPredicate(
                        format: "portfolio == %@ AND quantity > 0",
                        portfolio
                    )

                    for holding in try context.fetch(holdingsRequest) {
                        guard let stock = holding.stock else { continue }

                        let priceRequest = NSFetchRequest<DailyPriceBar>(
                            entityName: "DailyPriceBar"
                        )
                        priceRequest.predicate = NSPredicate(
                            format: "stock == %@ AND tradingDate < %@ AND closePrice > 0",
                            stock,
                            UTCDateBoundary.endExclusive(for: date) as NSDate
                        )
                        priceRequest.sortDescriptors = [
                            NSSortDescriptor(key: "tradingDate", ascending: false)
                        ]
                        priceRequest.fetchLimit = 1

                        guard let priceBar = try context.fetch(priceRequest).first else {
                            continue
                        }

                        let rawCurrency = priceBar.currencyCode
                            ?? stock.currencyCode
                            ?? "GBP"
                        let currency = MarketDataCurrencyCode.isPence(rawCurrency)
                            ? "GBP"
                            : MarketDataCurrencyCode.normalized(rawCurrency)

                        if currency != "GBP" {
                            currencies.insert(currency)
                        }
                    }
                }

                return currencies.sorted().map { RequiredRate(currencyCode: $0) }
            }
        } catch {
            exchangeRateLogger.error("Finding required exchange rates failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        for requiredRate in requiredRates {
            let currency = requiredRate.currencyCode

            do {
                let alreadyStored = try await context.perform {
                    do {
                        _ = try ExchangeRateLookupService().rate(
                            from: currency,
                            to: "GBP",
                            on: date,
                            in: context
                        )
                        return true
                    } catch is ExchangeRateLookupError {
                        return false
                    }
                }
                guard !alreadyStored else { continue }

                let fetched = try await fetchRate(
                    from: currency,
                    on: date
                )

                try await context.perform {
                    let rateDay = ExchangeRateLookupService.calendar.startOfDay(
                        for: fetched.rateDate
                    )
                    let nextDay = ExchangeRateLookupService.calendar.date(
                        byAdding: .day,
                        value: 1,
                        to: rateDay
                    ) ?? rateDay

                    let request = NSFetchRequest<ExchangeRate>(
                        entityName: "ExchangeRate"
                    )
                    request.predicate = NSPredicate(
                        format: "baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@ AND rateDate >= %@ AND rateDate < %@",
                        currency,
                        "GBP",
                        rateDay as NSDate,
                        nextDay as NSDate
                    )
                    request.fetchLimit = 1

                    let storedRate = try context.fetch(request).first
                        ?? ExchangeRate(
                            context: context,
                            rateDate: rateDay,
                            baseCurrencyCode: currency,
                            quoteCurrencyCode: "GBP",
                            rate: fetched.rate,
                            sourceIdentifier: fetched.sourceIdentifier,
                            fetchedAt: Date()
                        )

                    storedRate.rateDate = rateDay
                    storedRate.baseCurrencyCode = currency
                    storedRate.quoteCurrencyCode = "GBP"
                    storedRate.rate = NSDecimalNumber(decimal: fetched.rate)
                    storedRate.sourceIdentifier = fetched.sourceIdentifier
                    storedRate.fetchedAt = Date()

                    if context.hasChanges {
                        try context.save()
                    }
                }
            } catch {
                // Keep valuation available. It will report this holding as
                // missing FX rather than failing the entire portfolio screen.
                exchangeRateLogger.error("Fetching \(currency, privacy: .public)/GBP failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Prepares the historical FX pairs required by dividend payments.
    /// Requests are deduplicated by currency and payment date.
    func prepareRates(
        for requests: Set<HistoricalExchangeRateRequest>,
        in context: NSManagedObjectContext
    ) async throws {
        // The London Strategic Edge feed can return a complete daily USD/GBP
        // range in one request, avoiding one API call for every dividend date.
        // Preserve valid rates already stored for a requested payment date.
        // In particular, do not replace an explicitly stored historical rate
        // with a provider's newer revision during an otherwise idempotent
        // backfill.
        let usdDates = await context.perform {
            requests
                .filter { MarketDataCurrencyCode.normalized($0.currencyCode) == "USD" }
                .filter { request in
                    do {
                        _ = try ExchangeRateLookupService().rate(
                            from: "USD",
                            to: "GBP",
                            on: request.date,
                            in: context
                        )
                        return false
                    } catch {
                        return true
                    }
                }
                .map(\.date)
        }
        if let firstDate = usdDates.min(),
           let lastDate = usdDates.max(),
           let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                let provider = LondonStrategicEdgeProvider(apiKey: key)
                let points = try await provider.fetchDailyExchangeRates(
                    from: firstDate,
                    through: lastDate
                )
                try await context.perform {
                    for point in points where point.rate > .zero {
                        // The requested range may span dates that already
                        // have valid cached rates. Never overwrite those.
                        do {
                            _ = try ExchangeRateLookupService().rate(
                                from: point.baseCurrencyCode,
                                to: point.quoteCurrencyCode,
                                on: point.rateDate,
                                in: context
                            )
                            continue
                        } catch is ExchangeRateLookupError {
                            // No usable cached rate for this day; store provider data.
                        }

                        let rateDay = ExchangeRateLookupService.calendar.startOfDay(
                            for: point.rateDate
                        )
                        let nextDay = ExchangeRateLookupService.calendar.date(
                            byAdding: .day,
                            value: 1,
                            to: rateDay
                        ) ?? rateDay
                        let rateRequest = NSFetchRequest<ExchangeRate>(
                            entityName: "ExchangeRate"
                        )
                        rateRequest.predicate = NSPredicate(
                            format: "baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@ AND rateDate >= %@ AND rateDate < %@",
                            point.baseCurrencyCode,
                            point.quoteCurrencyCode,
                            rateDay as NSDate,
                            nextDay as NSDate
                        )
                        rateRequest.fetchLimit = 1
                        let storedRate = try context.fetch(rateRequest).first
                            ?? ExchangeRate(
                                context: context,
                                rateDate: rateDay,
                                baseCurrencyCode: point.baseCurrencyCode,
                                quoteCurrencyCode: point.quoteCurrencyCode,
                                rate: point.rate,
                                sourceIdentifier: provider.identifier
                            )
                        storedRate.rateDate = rateDay
                        storedRate.baseCurrencyCode = point.baseCurrencyCode
                        storedRate.quoteCurrencyCode = point.quoteCurrencyCode
                        storedRate.rate = NSDecimalNumber(decimal: point.rate)
                        storedRate.sourceIdentifier = provider.identifier
                        storedRate.fetchedAt = Date()
                    }
                    if context.hasChanges { try context.save() }
                }
            } catch {
                // Fall back to the existing per-date provider lookup below.
                exchangeRateLogger.error("Fetching historical USD exchange rates failed: \(error.localizedDescription, privacy: .public)")
            }
        }

        for request in requests.sorted(by: {
            if $0.currencyCode != $1.currencyCode {
                return $0.currencyCode < $1.currencyCode
            }
            return $0.date < $1.date
        }) {
            try Task.checkCancellation()
            let currency = MarketDataCurrencyCode.normalized(request.currencyCode)
            guard currency != "GBP" else { continue }

            let alreadyStored = try await context.perform {
                do {
                    _ = try ExchangeRateLookupService().rate(
                        from: currency,
                        to: "GBP",
                        on: request.date,
                        in: context
                    )
                    return true
                } catch is ExchangeRateLookupError {
                    return false
                }
            }
            guard !alreadyStored else { continue }

            let fetched = try await fetchRate(from: currency, on: request.date)
            try await context.perform {
                let rateDay = ExchangeRateLookupService.calendar.startOfDay(
                    for: fetched.rateDate
                )
                let nextDay = ExchangeRateLookupService.calendar.date(
                    byAdding: .day,
                    value: 1,
                    to: rateDay
                ) ?? rateDay
                let rateRequest = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
                rateRequest.predicate = NSPredicate(
                    format: "baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@ AND rateDate >= %@ AND rateDate < %@",
                    currency,
                    "GBP",
                    rateDay as NSDate,
                    nextDay as NSDate
                )
                rateRequest.fetchLimit = 1
                let storedRate = try context.fetch(rateRequest).first
                    ?? ExchangeRate(
                        context: context,
                        rateDate: rateDay,
                        baseCurrencyCode: currency,
                        quoteCurrencyCode: "GBP",
                        rate: fetched.rate,
                        sourceIdentifier: fetched.sourceIdentifier
                    )
                storedRate.rateDate = rateDay
                storedRate.baseCurrencyCode = currency
                storedRate.quoteCurrencyCode = "GBP"
                storedRate.rate = NSDecimalNumber(decimal: fetched.rate)
                storedRate.sourceIdentifier = fetched.sourceIdentifier
                storedRate.fetchedAt = Date()
                if context.hasChanges {
                    try context.save()
                }
            }
        }
    }

    private func fetchRate(
        from currency: String,
        on date: Date
    ) async throws -> (rate: Decimal, rateDate: Date, sourceIdentifier: String) {
        if let key = try MarketDataCredentialStore.credential(for: .twelveData),
           !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                let provider = TwelveDataProvider(apiKey: key)
                let rate = try await provider.fetchExchangeRate(
                    from: currency,
                    to: "GBP",
                    on: date
                )
                return (rate, ExchangeRateLookupService.calendar.startOfDay(for: date), provider.identifier)
            } catch {
                // The LSE feed is a useful fallback for USD/GBP.
                guard currency == "USD" else { throw error }
            }
        }

        guard currency == "USD",
              let key = try MarketDataCredentialStore.credential(for: .londonStrategicEdge),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExchangeRateLookupError.rateNotFound(
                baseCurrency: currency,
                quoteCurrency: "GBP",
                onOrBefore: date
            )
        }

        let provider = LondonStrategicEdgeProvider(apiKey: key)
        let points = try await provider.fetchDailyExchangeRates(
            from: date,
            through: date
        )
        guard let point = points.max(by: { $0.rateDate < $1.rateDate }),
              point.rate > .zero else {
            throw ExchangeRateLookupError.rateNotFound(
                baseCurrency: currency,
                quoteCurrency: "GBP",
                onOrBefore: date
            )
        }

        return (point.rate, point.rateDate, provider.identifier)
    }
}


/// A historical currency/date pair needed to calculate a dividend payment.
struct HistoricalExchangeRateRequest: Hashable {
    let currencyCode: String
    let date: Date
}
