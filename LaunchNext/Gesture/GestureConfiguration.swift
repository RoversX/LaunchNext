import Foundation

enum GestureDeviceSelectionMode: String, CaseIterable, Codable, Identifiable {
    case automatic
    case selected

    var id: String { rawValue }
}

struct GestureConfiguration: Equatable {
    var isEnabled: Bool
    var closeOnPinchOutEnabled: Bool = false
    var tapEnabled: Bool = false
    var tapTogglesWindow: Bool = false
    var deviceSelectionMode: GestureDeviceSelectionMode = .automatic
    var selectedDeviceIDs: [String] = []
    var requiredFingerCount: Int = 4
    /// Optional second finger count that is also accepted (e.g. 5 when
    /// requiredFingerCount is 4), so either pinch works.
    var alternateFingerCount: Int? = nil
    var stableContactDuration: TimeInterval = 0.03
    var openTriggerScaleRatio: Double = 0.84
    var closeTriggerScaleRatio: Double = 1.06
    var openPerFingerRadiusRatio: Double = 0.96
    var closeLeadingFingerRadiusRatio: Double = 1.12
    var minimumOpenParticipatingFingerCount: Int = 3
    var minimumCloseLeadingGap: Double = 0.06
    var maximumCloseSupportingSpread: Double = 0.22
    var requiredConsecutiveMatches: Int = 2
    var cooldownDuration: TimeInterval = 0.3
    var maximumCentroidDriftRatio: Double = 0.55
    var minimumBaselineScale: Double = 0.10
    var tapMaxDuration: TimeInterval = 0.20
    var tapMaxFingerMovement: Double = 0.045
    var tapMaxScaleDeviation: Double = 0.10

    func acceptsFingerCount(_ count: Int) -> Bool {
        count == requiredFingerCount || count == alternateFingerCount
    }

    var minimumAcceptedFingerCount: Int {
        min(requiredFingerCount, alternateFingerCount ?? requiredFingerCount)
    }

    /// Applies a 0...1 sensitivity. 0 keeps the default thresholds. Higher
    /// values need a smaller pinch to open, accept a plain spread (without a
    /// leading thumb) to close, and trigger after a single matching frame.
    mutating func applySensitivity(_ rawSensitivity: Double) {
        let s = min(max(rawSensitivity, 0), 1)
        guard s > 0 else { return }
        openTriggerScaleRatio = 0.84 + 0.08 * s
        closeTriggerScaleRatio = 1.06 - 0.03 * s
        closeLeadingFingerRadiusRatio = 1.12 - 0.07 * s
        minimumCloseLeadingGap = 0.06 * (1 - s)
        maximumCloseSupportingSpread = 0.22 + 0.20 * s
        requiredConsecutiveMatches = s >= 0.5 ? 1 : 2
    }
}
