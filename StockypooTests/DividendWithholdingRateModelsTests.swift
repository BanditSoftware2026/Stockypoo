import Foundation
import XCTest
@testable import Stockypoo

final class DividendWithholdingRateModelsTests: XCTestCase {
    func testDecodesPublishedDatasetAndFindsOnlyVerifiedTreatyRates() throws {
        let json = """
        {
          "schemaVersion": 1,
          "investorResidenceCountry": "GB",
          "incomeType": "dividend",
          "rateBasis": "ukTreatyPortfolioMaximum",
          "description": "Treaty ceiling.",
          "generatedAt": "2026-12-22",
          "sourceAuthority": "HM Revenue & Customs",
          "records": [
            {
              "sourceCountry": "US",
              "treatyRate": 0.15,
              "article": "10",
              "hmrcManualReference": "DT19852",
              "sourceURL": "https://www.gov.uk/example",
              "treatyTextURL": "https://www.gov.uk/example-treaty",
              "reviewStatus": "verified"
            },
            {
              "sourceCountry": "CA",
              "treatyRate": 0.15,
              "article": "10",
              "reviewStatus": "reviewRequired"
            }
          ]
        }
        """.data(using: .utf8)!

        let dataset = try JSONDecoder().decode(
            DividendWithholdingRateDataset.self,
            from: json
        )

        XCTAssertEqual(dataset.verifiedTreatyRate(for: "us"), Decimal(string: "0.15"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: "CA"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: "GB"))
        XCTAssertNil(dataset.verifiedTreatyRate(for: ""))
    }
}
