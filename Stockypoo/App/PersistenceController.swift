import CoreData
import Foundation

/// Owns the Core Data stack used by Stockypoo.
final class PersistenceController {

    static let shared = PersistenceController()

    let container: NSPersistentContainer

    init(inMemory: Bool = false) {
        container = NSPersistentContainer(name: "Stockypoo")

        if inMemory {
            let description = NSPersistentStoreDescription()
            description.type = NSInMemoryStoreType
            container.persistentStoreDescriptions = [description]
        }

        // Allow existing stores to adopt additive model changes such as isArchived.
        container.persistentStoreDescriptions.forEach { description in
            description.shouldMigrateStoreAutomatically = true
            description.shouldInferMappingModelAutomatically = true
        }

        container.loadPersistentStores { _, error in
            guard let error = error else { return }
            fatalError("Unable to load Stockypoo Core Data store: \(error)")
        }

        container.viewContext.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        container.viewContext.shouldDeleteInaccessibleFaults = true
        container.viewContext.automaticallyMergesChangesFromParent = true
    }

    /// Saves the view context when it contains changes.
    func save() throws {
        let context = container.viewContext
        guard context.hasChanges else { return }
        try context.save()
    }
}