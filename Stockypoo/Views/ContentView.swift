import SwiftUI


import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.system(size: 48))
                    .foregroundColor(.blue)

                Text("Welcome to Stockypoo")
                    .font(.title2)
                    .fontWeight(.semibold)

                Text("Your investment simulator is ready to be built.")
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                Text("Create your first portfolio in the next development step.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Stockypoo")
        }
        .navigationViewStyle(.stack)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
