import Foundation
import CoreData

struct PortfolioDiversificationService {
    func analyseAsync(
        portfolioObjectIDs: [NSManagedObjectID],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date = Date(),
        persistentStoreCoordinator: NSPersistentStoreCoordinator
    ) async throws -> PortfolioDiversificationReport {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = persistentStoreCoordinator
        return try await context.perform {
            let portfolios = portfolioObjectIDs.compactMap {
                try? context.existingObject(with: $0) as? Portfolio
            }.filter { !$0.isArchived }
            return try self.analyse(portfolios: portfolios, selectedPortfolioID: selectedPortfolioID, period: period, asOf: date, in: context)
        }
    }

    /// Loads the data, then builds the report from it.
    func analyse(
        portfolios: [Portfolio],
        selectedPortfolioID: UUID?,
        period: PortfolioCorrelationPeriod,
        asOf date: Date,
        in context: NSManagedObjectContext
    ) throws -> PortfolioDiversificationReport {
        let input = try PortfolioDiversificationDataLoader().load(
            portfolios: portfolios,
            selectedPortfolioID: selectedPortfolioID,
            period: period,
            asOf: date,
            in: context
        )
        return PortfolioDiversificationReportBuilder.build(from: input)
    }
}
