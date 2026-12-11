import Foundation
import CoreData

enum ExchangeRateLookupError: Error, LocalizedError, Equatable {
    case rateNotFound(baseCurrency: String, quoteCurrency: String, onOrBefore: Date)

    var errorDescription: String? {
        switch self {
        case let .rateNotFound(baseCurrency, quoteCurrency, date):
            return "No exchange rate was found for \(baseCurrency)/\(quoteCurrency) on or before \(date)."
        }
    }
}

/// Finds a recorded conversion rate using the convention:
/// 1 unit of base currency = rate units of quote currency.
///
/// If only the reverse pair is stored, the reciprocal is returned.
/// The most recent rate dated on or before the requested date is selected.
struct ExchangeRateLookupService {

    func rate(
        from baseCurrencyCode: String,
        to quoteCurrencyCode: String,
        on date: Date,
        in context: NSManagedObjectContext
    ) throws -> Decimal {

        let base = baseCurrencyCode.uppercased()
        let quote = quoteCurrencyCode.uppercased()

        guard !base.isEmpty, !quote.isEmpty else {
            throw ExchangeRateLookupError.rateNotFound(
                baseCurrency: base,
                quoteCurrency: quote,
                onOrBefore: date
            )
        }

        if base == quote {
            return 1
        }

        let request = NSFetchRequest<ExchangeRate>(entityName: "ExchangeRate")
        request.predicate = NSPredicate(
            format: "rateDate <= %@ AND ((baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@) OR (baseCurrencyCode ==[c] %@ AND quoteCurrencyCode ==[c] %@))",
            date as NSDate,
            base,
            quote,
            quote,
            base
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "rateDate", ascending: false)
        ]
        
        

        for storedRate in try context.fetch(request) {
            guard
                let storedRateValue = storedRate.rate,
                let storedBase = storedRate.baseCurrencyCode?.uppercased(),
                let storedQuote = storedRate.quoteCurrencyCode?.uppercased()
            else {
                continue
            }

            let value = storedRateValue.decimalValue

            guard value > .zero else {
                continue
            }

            if storedBase == base && storedQuote == quote {
                return value
            }

            if storedBase == quote && storedQuote == base {
                return 1 / value
            }
        }

        throw ExchangeRateLookupError.rateNotFound(
            baseCurrency: base,
            quoteCurrency: quote,
            onOrBefore: date
        )
    }
}
