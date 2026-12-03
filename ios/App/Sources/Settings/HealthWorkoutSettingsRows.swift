import SwiftUI

/// Apple Health workout options (Settings > Apple Health).
struct HealthWorkoutSettingsRows: View {
    @State private var save = WorkoutPrefs.saveToHealth
    @State private var activity = WorkoutPrefs.activity

    var body: some View {
        Toggle("Save runs as workouts", isOn: $save)
            .onChange(of: save) { _, v in WorkoutPrefs.saveToHealth = v }
        Picker("Workout type", selection: $activity) {
            ForEach(WatchActivity.allCases, id: \.self) { Text($0 == .running ? "Running" : "Walking").tag($0) }
        }
        .onChange(of: activity) { _, v in WorkoutPrefs.activity = v }
    }
}
