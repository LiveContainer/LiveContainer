import SwiftUI

struct Progress: Codable {
    var launches: Int
    var taps: Int
    var updated: String
}

final class Store: ObservableObject {
    @Published var progress: Progress
    private let url: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        url = docs.appendingPathComponent("progress.json")
        if let data = try? Data(contentsOf: url),
           let p = try? JSONDecoder().decode(Progress.self, from: data) {
            progress = p
        } else {
            progress = Progress(launches: 0, taps: 0, updated: "")
        }
        progress.launches += 1
        save()
    }

    func tap() {
        progress.taps += 1
        save()
    }

    private func save() {
        progress.updated = ISO8601DateFormatter().string(from: Date())
        if let data = try? JSONEncoder().encode(progress) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

@main
struct CrowTestApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(store)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: Store
    private let navy = Color(red: 27 / 255, green: 40 / 255, blue: 56 / 255)

    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }

    var body: some View {
        ZStack {
            navy.ignoresSafeArea()
            VStack(spacing: 20) {
                Text("Crow Test App")
                    .font(.headline)
                    .foregroundColor(.gray)
                Text("v\(info["CFBundleShortVersionString"] as? String ?? "?")")
                    .font(.system(size: 64, weight: .bold))
                    .foregroundColor(.white)
                Text("build \(info["CFBundleVersion"] as? String ?? "?")")
                    .font(.system(size: 36, weight: .semibold))
                    .foregroundColor(.white)
                Text("Launched \(store.progress.launches) times")
                    .foregroundColor(.white)
                Button(action: { store.tap() }) {
                    Text("Taps: \(store.progress.taps)")
                        .font(.title)
                        .foregroundColor(.white)
                        .padding(.horizontal, 40)
                        .padding(.vertical, 16)
                        .background(Color(red: 102 / 255, green: 192 / 255, blue: 244 / 255).opacity(0.35))
                        .cornerRadius(12)
                }
                Text("Saved in Documents/progress.json")
                    .font(.footnote)
                    .foregroundColor(.gray)
            }
        }
    }
}
