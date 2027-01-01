// The real one lives in a SwiftUI sheet (AutomixModelsSheet.swift). The store
// only asks whether an automatic model update may use the connection in hand.
@MainActor
enum AutomixModelsPolicy {
    static var allowMetered = true
}
