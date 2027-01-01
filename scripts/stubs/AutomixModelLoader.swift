// The overlay cache only asks whether the Neural Engine beat model is loaded.
// Without it (as here) a cached rhythm grid is returned as saved.
enum AutomixModelLoader {
    static let hasNeuralEngineBeatModel = false
}
