import SwiftUI
import CoreData

struct ClearAllDataSection: View {
    @Environment(\.managedObjectContext) private var context

    let onCleared: () -> Void

    @State private var showingConfirmation = false
    @State private var isClearing = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            Button(role: .destructive) {
                showingConfirmation = true
            } label: {
                if isClearing {
                    ProgressView()
                } else {
                    Label("Clear all data", systemImage: "trash")
                }
            }
            .disabled(isClearing)

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
        } header: {
            Text("Reset Stockypoo")
        } footer: {
            Text("Removes all portfolios, the stock catalogue, purchases, sales, dividends and market data. Tax and bank settings and your API key are kept.")
        }
        .alert("Clear all data?", isPresented: $showingConfirmation) {
            Button("Clear All Data", role: .destructive, action: clearAllData)
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("All portfolios, stocks, transactions, dividends and market data will be permanently deleted. This cannot be undone.")
        }
    }

    private func clearAllData() {
        guard let coordinator = context.persistentStoreCoordinator else { return }
        guard DataActivityCoordinator.shared.beginClearing() else {
            errorMessage = "Data is still being updated. Please try again shortly."
            return
        }
        isClearing = true
        errorMessage = nil

        Task { @MainActor in
            defer {
                isClearing = false
                DataActivityCoordinator.shared.endClearing()
            }
            await PersistenceController.shared.waitForTaxCashMigration()

            let background = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            background.persistentStoreCoordinator = coordinator

            do {
                try await background.perform {
                    try ClearAllDataService().clearAllData(in: background)
                }
                onCleared()
            } catch {
                errorMessage = "Nothing was deleted. \(error.localizedDescription)"
            }
        }
    }
}