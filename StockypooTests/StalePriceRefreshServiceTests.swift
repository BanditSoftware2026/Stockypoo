import Foundation
import XCTest
@testable import Stockypoo

final class StalePriceRefreshServiceTests: XCTestCase {

    func testOnlyStaleAndMissingPricesAreRequested() {
        let stale = holding(.stalePrice)
        let missing = holding(.missingPrice)
        let valuation = PortfolioMarketValuation(
            portfolioID: UUID(),
            valuationDate: Date(),
            holdings: [stale, missing, holding(.valued), holding(.missingExchangeRate)],
            skippedHoldingCount: 0
        )

        XCTAssertEqual(
            StalePriceRefreshService.stockIDsNeedingPrices(in: valuation),
            [stale.stockID, missing.stockID]
        )
    }

    private func holding(_ status: PortfolioMarketValuationStatus) -> HoldingMarketValuation {
        HoldingMarketValuation(
            holdingID: UUID(),
            stockID: UUID(),
            symbol: "TEST",
            companyName: "Test Inc",
            quantity: 1,
            costBasisGBP: 1,
            priceDate: nil,
            priceCurrencyCode: nil,
            pricePerShare: nil,
            exchangeRateToGBP: nil,
            marketValueGBP: nil,
            unrealisedGainLossGBP: nil,
            status: status,
            message: nil
        )
    }
}
