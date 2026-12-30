import CoreData
import XCTest
@testable import Stockypoo

@MainActor
final class ClearAllDataServiceTests: XCTestCase {
    private let suiteName = "ClearAllDataServiceTests"

    func testRemovesDataAndKeepsSettings() throws {
        let persistence = PersistenceController(inMemory: true)
        let context = persistence.container.viewContext
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try insertOneOfEveryEntity(in: context)
        defaults.set(["id"], forKey: "portfolioDisplayOrder")
        defaults.set(true, forKey: "performanceHistory.rebuilt.v5.id")
        let bandCount = try count("TaxBand", in: context)

        try ClearAllDataService(defaults: defaults).clearAllData(in: context)

        for name in ClearAllDataService.clearedEntityNames {
            XCTAssertEqual(try count(name, in: context), 0, name)
        }
        XCTAssertGreaterThan(try count("SimulationSettings", in: context), 0)
        XCTAssertGreaterThan(try count("TaxYearRules", in: context), 0)
        XCTAssertEqual(try count("TaxBand", in: context), bandCount)
        XCTAssertNil(defaults.object(forKey: "portfolioDisplayOrder"))
        XCTAssertNil(defaults.object(forKey: "performanceHistory.rebuilt.v5.id"))
    }

    func testFailedSaveKeepsDataAndDefaults() throws {
        let persistence = PersistenceController(inMemory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try insertOneOfEveryEntity(in: persistence.container.viewContext)
        defaults.set(["id"], forKey: "portfolioDisplayOrder")
        let context = FailingSaveContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = persistence.container.persistentStoreCoordinator

        XCTAssertThrowsError(try ClearAllDataService(defaults: defaults).clearAllData(in: context))

        for name in ClearAllDataService.clearedEntityNames {
            XCTAssertGreaterThan(try count(name, in: context), 0, name)
        }
        XCTAssertFalse(context.hasChanges)
        XCTAssertNotNil(defaults.object(forKey: "portfolioDisplayOrder"))
    }

    func testEveryEntityIsEitherClearedOrKept() {
        let model = PersistenceController(inMemory: true).container.managedObjectModel
        XCTAssertEqual(
            Set(model.entities.compactMap(\.name)),
            Set(ClearAllDataService.clearedEntityNames + ClearAllDataService.keptEntityNames)
        )
    }

    /// Inserts and saves one object per entity, filling whatever the model requires.
    private func insertOneOfEveryEntity(in context: NSManagedObjectContext) throws {
        let names = ClearAllDataService.clearedEntityNames + ClearAllDataService.keptEntityNames
        let objects = Dictionary(uniqueKeysWithValues: names.map {
            ($0, NSEntityDescription.insertNewObject(forEntityName: $0, into: context))
        })

        for object in objects.values {
            for (key, attribute) in object.entity.attributesByName
            where !attribute.isOptional && object.value(forKey: key) == nil {
                switch attribute.attributeType {
                case .stringAttributeType: object.setValue("x", forKey: key)
                case .dateAttributeType: object.setValue(Date(), forKey: key)
                case .UUIDAttributeType: object.setValue(UUID(), forKey: key)
                default: XCTFail("No test value for \(key)")
                }
            }
            for (key, relationship) in object.entity.relationshipsByName
            where !relationship.isOptional && !relationship.isToMany {
                let destination = try XCTUnwrap(relationship.destinationEntity?.name)
                object.setValue(objects[destination], forKey: key)
            }
        }
        try context.save()
    }

    private func count(_ entityName: String, in context: NSManagedObjectContext) throws -> Int {
        try context.count(for: NSFetchRequest<NSManagedObject>(entityName: entityName))
    }
}

private final class FailingSaveContext: NSManagedObjectContext {
    override func save() throws {
        throw CocoaError(.coreData)
    }
}
