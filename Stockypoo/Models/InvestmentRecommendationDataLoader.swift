import CoreData
import Foundation

/// Owns Core Data queries for the local investment recommendation ledger.
struct InvestmentRecommendationDataLoader {

    let context: NSManagedObjectContext

    /// Returns recommendations newest first.
    func recommendations() throws -> [InvestmentRecommendation] {
        let request = NSFetchRequest<RecommendationRecord>(entityName: "RecommendationRecord")
        request.sortDescriptors = [
            NSSortDescriptor(key: "recommendationDate", ascending: false),
            NSSortDescriptor(key: "createdAt", ascending: false)
        ]
        request.returnsObjectsAsFaults = false
        return try context.fetch(request).map { try $0.makeRecommendation() }
    }

    /// Finds a recommendation by its stable domain identifier.
    func recommendation(withID id: UUID) throws -> RecommendationRecord? {
        let request = NSFetchRequest<RecommendationRecord>(entityName: "RecommendationRecord")
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    /// Finds an active recommendation for the same exchange and symbol.
    func activeRecommendation(symbol: String, exchangeCode: String) throws -> RecommendationRecord? {
        let activeStatuses = RecommendationStatus.allCases
            .filter(\.isActiveForDuplicateChecking)
            .map(\.rawValue)
        let request = NSFetchRequest<RecommendationRecord>(entityName: "RecommendationRecord")
        request.predicate = NSPredicate(
            format: "symbol ==[c] %@ AND exchangeCode ==[c] %@ AND statusRawValue IN %@",
            symbol,
            exchangeCode,
            activeStatuses
        )
        request.sortDescriptors = [
            NSSortDescriptor(key: "createdAt", ascending: false)
        ]
        request.fetchLimit = 1
        return try context.fetch(request).first
    }
}
