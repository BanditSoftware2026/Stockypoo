import XCTest
@testable import Stockypoo

@MainActor
final class DataActivityCoordinatorTests: XCTestCase {

    func testClearingWaitsForAllActivities() {
        let coordinator = DataActivityCoordinator()
        XCTAssertTrue(coordinator.beginActivity())
        XCTAssertTrue(coordinator.beginActivity())

        coordinator.endActivity()
        XCTAssertFalse(coordinator.beginClearing())

        coordinator.endActivity()
        XCTAssertTrue(coordinator.beginClearing())
    }

    func testFullLifecycle() {
        let coordinator = DataActivityCoordinator()

        XCTAssertTrue(coordinator.beginActivity())
        XCTAssertFalse(coordinator.beginClearing())
        coordinator.endActivity()

        XCTAssertTrue(coordinator.beginClearing())
        XCTAssertFalse(coordinator.beginActivity())
        coordinator.endClearing()

        XCTAssertTrue(coordinator.beginActivity())
        coordinator.endActivity()
    }

    func testActivitiesCannotStartWhileClearing() {
        let coordinator = DataActivityCoordinator()
        XCTAssertTrue(coordinator.beginClearing())
        XCTAssertFalse(coordinator.beginActivity())

        coordinator.endClearing()
        XCTAssertTrue(coordinator.beginActivity())
    }
}
