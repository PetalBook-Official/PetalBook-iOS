import SwiftUI

@main
struct EngineTestApp: App {
    @State private var runner = Runner()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            List {
                Section {
                    Text(runner.title).font(.headline)
                    Text(runner.detail).font(.footnote).monospaced()
                }
                ForEach(Array(runner.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.footnote).monospaced()
                }
            }
            .task { await runner.start() }
        }
        .onChange(of: phase) { _, phase in
            runner.scene(phase == .active ? "active" : phase == .inactive ? "inactive" : "background")
        }
    }
}
