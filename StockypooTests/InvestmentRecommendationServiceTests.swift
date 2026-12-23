import XCTest
import CoreData
@testable import Stockypoo

@MainActor
final class InvestmentRecommendationServiceTests: XCTestCase {

    func testSavePersistsRecommendationWithoutCreatingHoldingOrTrade() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let service = InvestmentRecommendationService(context: context)
        let date = Date(timeIntervalSince1970: 1_800_000_000)

        let saved = try service.save(makeDraft(), at: date)

        XCTAssertEqual(saved.symbol, "ABC")
        XCTAssertEqual(saved.exchangeCode, "LSE")
        XCTAssertEqual(saved.status, .saved)
        XCTAssertEqual(saved.statusHistory.map(\.toStatus), [.saved])
        XCTAssertEqual(saved.referencePrice, Decimal(string: "12.34")!)
        XCTAssertEqual(saved.createdAt, date)
        XCTAssertEqual(saved.evidence.count, 1)
        XCTAssertEqual(try InvestmentRecommendationDataLoader(context: context).recommendations(), [saved])

        let holdings = try context.count(for: NSFetchRequest<Holding>(entityName: "Holding"))
        let trades = try context.count(for: NSFetchRequest<TradeTransaction>(entityName: "TradeTransaction"))
        XCTAssertEqual(holdings, 0)
        XCTAssertEqual(trades, 0)
    }

    func testSaveNormalisesInstrumentIdentity() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)
        let draft = makeDraft(symbol: " abc ", exchangeCode: " lse ")

        let saved = try service.save(draft)

        XCTAssertEqual(saved.symbol, "ABC")
        XCTAssertEqual(saved.exchangeCode, "LSE")
    }

    func testSaveRejectsDuplicateActiveRecommendation() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)
        let first = try service.save(makeDraft())

        XCTAssertThrowsError(try service.save(makeDraft())) { error in
            XCTAssertEqual(
                error as? InvestmentRecommendationError,
                .duplicateActiveRecommendation(existingID: first.id)
            )
        }
    }

    func testRejectedRecommendationCanBeReconsideredLater() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)
        let first = try service.save(makeDraft())
        _ = try service.updateStatus(recommendationID: first.id, to: .rejected)

        let second = try service.save(makeDraft())

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(second.status, .saved)
    }

    func testStatusTransitionsRejectInvalidChanges() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)
        let saved = try service.save(makeDraft())

        let accepted = try service.updateStatus(recommendationID: saved.id, to: .accepted)
        XCTAssertEqual(accepted.status, .accepted)
        XCTAssertEqual(accepted.statusHistory.map(\.toStatus), [.saved, .accepted])

        XCTAssertThrowsError(
            try service.updateStatus(recommendationID: saved.id, to: .rejected)
        ) { error in
            XCTAssertEqual(
                error as? InvestmentRecommendationError,
                .invalidStatusTransition(from: .accepted, to: .rejected)
            )
        }
    }

    func testNotesCanBeUpdatedWithoutChangingEvidence() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)
        let saved = try service.save(makeDraft())

        let updated = try service.updateNotes(
            recommendationID: saved.id,
            notes: "  Revisit after next results  "
        )

        XCTAssertEqual(updated.userNotes, "Revisit after next results")
        XCTAssertEqual(updated.evidence, saved.evidence)
        XCTAssertEqual(updated.investmentThesis, saved.investmentThesis)
    }

    func testSaveRejectsMissingEvidence() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)

        XCTAssertThrowsError(
            try service.save(makeDraft(evidence: []))
        ) { error in
            XCTAssertEqual(error as? InvestmentRecommendationError, .missingEvidence)
        }
    }

    func testMigrationToV15PreservesExistingStocksAndCreatesEmptyRecommendationLedger() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let oldStore = try loadContainer(model: "StockypooV14", at: url)
        let oldStock = NSEntityDescription.insertNewObject(
            forEntityName: "Stock",
            into: oldStore.viewContext
        )
        oldStock.setValue(UUID(), forKey: "id")
        oldStock.setValue("LLOY", forKey: "symbol")
        oldStock.setValue("Lloyds Banking Group", forKey: "companyName")
        oldStock.setValue("LSE", forKey: "exchangeCode")
        oldStock.setValue("GB", forKey: "countryCode")
        oldStock.setValue("GBP", forKey: "currencyCode")
        try oldStore.viewContext.save()

        for store in oldStore.persistentStoreCoordinator.persistentStores {
            try oldStore.persistentStoreCoordinator.remove(store)
        }

        let newStore = try loadContainer(model: "StockypooV15", at: url)
        let stocks = try newStore.viewContext.fetch(
            NSFetchRequest<NSManagedObject>(entityName: "Stock")
        )
        let recommendations = try newStore.viewContext.count(
            for: NSFetchRequest<NSFetchRequestResult>(entityName: "RecommendationRecord")
        )

        XCTAssertEqual(stocks.count, 1)
        XCTAssertEqual(stocks.first?.value(forKey: "symbol") as? String, "LLOY")
        XCTAssertEqual(recommendations, 0)
    }

    func testSaveRejectsNonPositiveReferencePrice() throws {
        let persistence = PersistenceController(inMemory: true)
        let service = InvestmentRecommendationService(context: persistence.container.viewContext)

        XCTAssertThrowsError(
            try service.save(makeDraft(referencePrice: .zero))
        ) { error in
            XCTAssertEqual(error as? InvestmentRecommendationError, .invalidReferencePrice)
        }
    }

    private func loadContainer(model name: String, at url: URL) throws -> NSPersistentContainer {
        let modelURL = try XCTUnwrap(
            Bundle(for: PersistenceController.self).url(
                forResource: name,
                withExtension: "mom",
                subdirectory: "Stockypoo.momd"
            )
        )
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
        model.entities.forEach {
            $0.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        }

        let container = NSPersistentContainer(
            name: "Stockypoo",
            managedObjectModel: model
        )
        let description = NSPersistentStoreDescription(url: url)
        description.shouldMigrateStoreAutomatically = true
        description.shouldInferMappingModelAutomatically = true
        container.persistentStoreDescriptions = [description]

        var loadError: Error?
        container.loadPersistentStores { _, error in
            loadError = error
        }
        if let loadError {
            throw loadError
        }
        return container
    }

    private func makeDraft(
        symbol: String = "ABC",
        exchangeCode: String = "LSE",
        evidence: [RecommendationEvidence]? = nil,
        referencePrice: Decimal = Decimal(string: "12.34")!
    ) -> InvestmentRecommendationDraft {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        return InvestmentRecommendationDraft(
            symbol: symbol,
            companyName: "Example plc",
            exchangeCode: exchangeCode,
            exchangeMIC: "XLON",
            assetTypeRawValue: "stock",
            referencePrice: referencePrice,
            referencePriceCurrencyCode: "GBP",
            referencePriceObservedAt: date,
            referencePriceSource: "Test market-data provider",
            investmentHorizon: "3–5 years",
            investmentThesis: "A test investment thesis.",
            strengths: ["Strong balance sheet"],
            risks: ["Cyclical demand"],
            valuationSummary: "Illustrative valuation summary.",
            targetPrice: Decimal(string: "15.00"),
            downsideScenario: "Earnings contract.",
            evidence: evidence ?? [
                RecommendationEvidence(
                    title: "Annual report",
                    publisher: "Example plc",
                    url: "https://example.com/report",
                    sourceType: "company_filing",
                    publishedAt: date,
                    retrievedAt: date,
                    provider: "Test",
                    supportedClaim: "Supports the balance-sheet assessment."
                )
            ],
            assessmentVersion: "initial-1"
        )
    }
}
