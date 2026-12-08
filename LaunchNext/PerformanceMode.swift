import Foundation
import os

nonisolated enum PerformanceMode: String, CaseIterable, Identifiable, Sendable {
    case full
    case lean

    var id: String { rawValue }

    static let userDefaultsKey = "performanceMode"

    private static let activeMode = OSAllocatedUnfairLock(initialState: loadSavedMode())

    private static func loadSavedMode() -> PerformanceMode {
        if let raw = UserDefaults.standard.string(forKey: userDefaultsKey),
           let mode = PerformanceMode(rawValue: raw) {
            return mode
        }
        return .lean
    }

    static var current: PerformanceMode { activeMode.withLock { $0 } }

    @MainActor
    static func persist(_ mode: PerformanceMode) {
        activeMode.withLock { $0 = mode }
        UserDefaults.standard.set(mode.rawValue, forKey: userDefaultsKey)
    }
}
