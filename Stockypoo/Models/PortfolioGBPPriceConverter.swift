import Foundation
import CoreData

final class PortfolioGBPPriceConverter {
    private struct RateKey: Hashable { let currency: String; let day: Date }
    private let context: NSManagedObjectContext
    private let lookup: ExchangeRateLookupService
    private var rateCache: [RateKey: Decimal?] = [:]

    init(context: NSManagedObjectContext, lookup: ExchangeRateLookupService = ExchangeRateLookupService()) {
        self.context = context
        self.lookup = lookup
    }

    func convert(_ price: Decimal, currencyCode: String, on day: Date) -> Decimal? {
        guard price > .zero else { return nil }
        if MarketDataCurrencyCode.isPence(currencyCode) { return price / 100 }
        let currency = MarketDataCurrencyCode.normalized(currencyCode)
        guard currency != CurrencyCode.gbp else { return price }
        let key = RateKey(currency: currency, day: day)
        let rate: Decimal?
        if let cached = rateCache[key] { rate = cached }
        else {
            let fetched = (try? lookup.rate(from: currency, to: CurrencyCode.gbp, on: day, in: context))
                .flatMap { $0 > .zero ? $0 : nil }
            rateCache[key] = .some(fetched)
            rate = fetched
        }
        guard let rate else { return nil }
        return price * rate
    }
}
