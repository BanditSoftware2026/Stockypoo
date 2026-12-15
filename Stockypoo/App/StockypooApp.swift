import SwiftUI
import CoreData
import BackgroundTasks
import OSLog

private let backgroundSyncLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Stockypoo",
    category: "BackgroundSync"
)

@main
struct StockypooApp: App {
    private let persistenceController = PersistenceController.shared

    init() {
        MarketDataBackgroundSync.register()
        MarketDataBackgroundSync.scheduleInitialRun()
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
private enum MarketDataBackgroundSync {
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
            backgroundSyncLogger.error("Market data background scheduling failed: \\(error.localizedDescription, privacy: .public)")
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
                backgroundSyncLogger.error("Market data background sync failed: \\(error.localizedDescription, privacy: .public)")
                task.setTaskCompleted(success: false)
            }
        }

        task.expirationHandler = {
            operation.cancel()
        }
    }

    private static func synchronisePendingMarketData() async throws {
        let alphaVantageKey = try MarketDataCredentialStore.credential(for: .alphaVantage)
        let hasAlphaVantageKey = !(alphaVantageKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasAlphaVantageKey else { return }

        let context = PersistenceController.shared.container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let endDate = utcCalendar.startOfDay(for: Date())
        var firstError: Error?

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

                // Load split history before calculating dividend entitlements so
                // share counts reflect all corporate actions on each ex-date.
                let splitSummary = try await MarketDataStockSplitCatalogueSyncService()
                    .synchroniseActiveStocks(
                        from: startDate,
                        through: endDate,
                        using: provider,
                        in: context
                    )
                try await context.perform {
                    if context.hasChanges { try context.save() }
                }

                try Task.checkCancellation()

                _ = try await MarketDataDividendCatalogueSyncService().synchroniseActiveStocks(
                    from: startDate,
                    through: endDate,
                    using: provider,
                    in: context,
                    processPayments: splitSummary.failedCount == 0
                        && splitSummary.pendingCount == 0
                )
                try await context.perform {
                    if context.hasChanges { try context.save() }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                backgroundSyncLogger.error("Corporate actions background sync failed: \\(error.localizedDescription, privacy: .public)")
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
    }
}
