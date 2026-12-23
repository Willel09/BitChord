import SwiftUI

@main
struct BitChordSetupApp: App {
    @StateObject private var model: SetupModel
    init() {
        let mock = CommandLine.arguments.contains("-mock")
        _model = StateObject(wrappedValue: SetupModel(backend: mock ? MockBackend() : CLIBackend()))
    }
    var body: some Scene {
        WindowGroup("BitChord Setup") {
            ContentView(model: model)
                .frame(minWidth: 620, idealWidth: 660, minHeight: 700)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentMinSize)
    }
}
