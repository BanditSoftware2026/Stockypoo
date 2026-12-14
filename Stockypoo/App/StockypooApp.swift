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


/// Schedules resumable FX and corporate-action history work outside the foreground UI.
/// Each FX chunk and each successful stock sync is saved as a durable checkpoint.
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
                try await synchronisePendingMarketData()
                task.setTaskCompleted(success: true)
            } catch is CancellationError {
                task.setTaskCompleted(success: false)
            } catch {
                print("Market data background sync failed", error)
                task.setTaskCompleted(success: false)
            }
        }

        task.expirationHandler = {
            operation.cancel()
        }
    }

    private static func synchronisePendingMarketData() async throws {
        let lseKey = try MarketDataCredentialStore.credential(for: .londonStrategicEdge)
        let alphaVantageKey = try MarketDataCredentialStore.credential(for: .alphaVantage)
        let hasLSEKey = !(lseKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAlphaVantageKey = !(alphaVantageKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasLSEKey || hasAlphaVantageKey else { return }

        let context = PersistenceController.shared.container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let endDate = utcCalendar.startOfDay(for: Date())
        var firstError: Error?

        if hasLSEKey, let lseKey {
            do {
                let defaultFXStartDate = utcCalendar.date(
                    from: DateComponents(year: 2009, month: 9, day: 25)
                ) ?? endDate
                let savedStartTimestamp = UserDefaults.standard.double(
                    forKey: "Stockypoo.corporateActions.historyStartDate"
                )
                let configuredStartDate = savedStartTimestamp > 0
                    ? Date(timeIntervalSince1970: savedStartTimestamp)
                    : defaultFXStartDate
                let fxStartDate = utcCalendar.startOfDay(
                    for: max(defaultFXStartDate, configuredStartDate)
                )
                let provider = LondonStrategicEdgeProvider(apiKey: lseKey)

                _ = try await MarketDataExchangeRateSyncService().synchronise(
                    from: fxStartDate,
                    through: endDate,
                    using: provider,
                    in: context
                )
                try await context.perform {
                    if context.hasChanges { try context.save() }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                print("Daily FX background sync failed", error)
                firstError = error
            }
        }

        try Task.checkCancellation()

        if hasAlphaVantageKey, let alphaVantageKey {
            do {
                let provider = AlphaVantageProvider(apiKey: alphaVantageKey)
                let savedStartTimestamp = UserDefaults.standard.double(
                    forKey: "Stockypoo.corporateActions.historyStartDate"
                )
                let defaultStartDate = utcCalendar.date(
                    from: DateComponents(year: 2000, month: 1, day: 1)
                ) ?? endDate
                let startDate = utcCalendar.startOfDay(for: savedStartTimestamp > 0
                    ? Date(timeIntervalSince1970: savedStartTimestamp)
                    : defaultStartDate)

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
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                print("Corporate actions background sync failed", error)
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
    }
}
