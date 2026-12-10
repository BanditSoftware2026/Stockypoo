import Foundation
import CoreData

extension MarketDataSyncState {
    convenience init(
        context: NSManagedObjectContext,
        stock: Stock,
        providerIdentifier: String,
        coveredFromDate: Date,
        coveredThroughDate: Date,
        lastSyncedAt: Date = Date()
    ) {
        self.init(context: context)
        id = UUID()
        self.stock = stock
        self.providerIdentifier = providerIdentifier
        self.coveredFromDate = coveredFromDate
        self.coveredThroughDate = coveredThroughDate
        self.lastSyncedAt = lastSyncedAt
    }
}
