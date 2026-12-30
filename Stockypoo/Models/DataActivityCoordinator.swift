/// Keeps "Clear all data" and work that writes data from overlapping.
///
/// Any asynchronous task that writes to the store calls `beginActivity()`
/// before starting, and `endActivity()` when it finishes if that returned true.
@MainActor
final class DataActivityCoordinator {

    static let shared = DataActivityCoordinator()

    private var activityCount = 0
    private var isClearing = false

    /// Returns false while data is being cleared; the work must not start.
    func beginActivity() -> Bool {
        guard !isClearing else { return false }
        activityCount += 1
        return true
    }

    func endActivity() {
        assert(activityCount > 0, "endActivity() without beginActivity()")
        activityCount -= 1
    }

    /// Returns false if any work is still running.
    func beginClearing() -> Bool {
        guard !isClearing, activityCount == 0 else { return false }
        isClearing = true
        return true
    }

    func endClearing() {
        isClearing = false
    }
}
