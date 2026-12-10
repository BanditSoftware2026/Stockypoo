import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView {
                Label("Welcome to Stockypoo", systemImage: "chart.line.uptrend.xyaxis")
            } description: {
                Text("Your investment simulator is ready to be built.")
            } actions: {
                Text("Create your first portfolio in the next development step.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("Stockypoo")
        }
    }
}

#Preview {
    ContentView()
}