import Foundation
import CoreData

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

        let base = baseCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let quote = quoteCurrencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        guard base.count == 3, quote.count == 3 else {
            throw ExchangeRateLookupError.invalidCurrencyCode(
                base.count == 3 ? quote : base
            )
        }

        if base == quote {
            return 1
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
                return value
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
                return 1 / value
            }

            throw ExchangeRateLookupError.rateNotFound(
                baseCurrency: base,
                quoteCurrency: quote,
                onOrBefore: requestedDay
            )
        }
    }
}
