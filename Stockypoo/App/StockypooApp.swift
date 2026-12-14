import SwiftUI
import CoreData
import BackgroundTasks

@main
struct StockypooApp: App {
    private let persistenceController = PersistenceController.shared

    init() {
        CorporateActionsBackgroundSync.register()
        CorporateActionsBackgroundSync.scheduleInitialRun()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
        }
    }
}


/// Schedules resumable corporate-action work outside the foreground UI.
/// Successful stock syncs are checkpointed by the catalogue services, so a
/// later run naturally skips already-covered histories.
private enum CorporateActionsBackgroundSync {
    static let identifier = "uk.banditsoftware.Stockypoo.corporate-actions"

    static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(processingTask)
        }
    }

    static func scheduleInitialRun() {
        schedule(earliestBeginDate: Date().addingTimeInterval(15 * 60))
    }

    private static func scheduleNextDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let tomorrow = calendar.date(
            byAdding: .day,
            value: 1,
            to: calendar.startOfDay(for: Date())
        ) ?? Date().addingTimeInterval(24 * 60 * 60)
        schedule(earliestBeginDate: tomorrow.addingTimeInterval(5 * 60))
    }

    private static func schedule(earliestBeginDate: Date) {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = earliestBeginDate

        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print("Corporate actions background scheduling failed", error)
        }
    }

    private static func handle(_ task: BGProcessingTask) {
        scheduleNextDay()

        let operation = Task {
            do {
                try await synchronisePendingCorporateActions()
                task.setTaskCompleted(success: true)
            } catch is CancellationError {
                task.setTaskCompleted(success: false)
            } catch {
                print("Corporate actions background sync failed", error)
                task.setTaskCompleted(success: false)
            }
        }

        task.expirationHandler = {
            operation.cancel()
        }
    }

    private static func synchronisePendingCorporateActions() async throws {
        guard let apiKey = try MarketDataCredentialStore.credential(for: .alphaVantage),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

        let provider = AlphaVantageProvider(apiKey: apiKey)
        let context = PersistenceController.shared.container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let savedStartTimestamp = UserDefaults.standard.double(
            forKey: "Stockypoo.corporateActions.historyStartDate"
        )
        let defaultStartDate = utcCalendar.date(
            from: DateComponents(year: 2000, month: 1, day: 1)
        ) ?? Date()
        let startDate = utcCalendar.startOfDay(for: savedStartTimestamp > 0
            ? Date(timeIntervalSince1970: savedStartTimestamp)
            : defaultStartDate)
        let endDate = utcCalendar.startOfDay(for: Date())

        _ = try await MarketDataDividendCatalogueSyncService().synchroniseActiveStocks(
            from: startDate,
            through: endDate,
            using: provider,
            in: context
        )
        try await context.perform {
            if context.hasChanges { try context.save() }
        }

        try Task.checkCancellation()

        _ = try await MarketDataStockSplitCatalogueSyncService().synchroniseActiveStocks(
            from: startDate,
            through: endDate,
            using: provider,
            in: context
        )
        try await context.perform {
            if context.hasChanges { try context.save() }
        }
    }
}
