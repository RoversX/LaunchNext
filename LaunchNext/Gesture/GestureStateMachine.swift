import Foundation
import CoreGraphics

struct GestureTouchSample: Sendable {
    let id: Int32
    let point: CGPoint
}

enum GestureTriggerAction {
    case open
    case close
    case toggle
    case showDesktop
    case restoreWindows
}

struct GestureStateMachine {
    private struct TapMetrics {
        let initialPoints: [Int32: CGPoint]
        let baselineScale: Double
        let startedAt: TimeInterval
        var maxFingerMovement: Double
        var maxScaleDeviation: Double
        var beganDuringCooldown = false
    }

    private enum State {
        case idle
        case arming(ids: Set<Int32>, startedAt: TimeInterval, scales: [Double], centroids: [CGPoint], tapMetrics: TapMetrics)
        case tracking(
            ids: Set<Int32>,
            baselineScale: Double,
            baselineCentroid: CGPoint,
            baselineRadii: [Int32: Double],
            filteredScale: Double,
            consecutiveMatches: Int,
            tapMetrics: TapMetrics
        )
        case triggered
        case cooldown(until: TimeInterval, heldIDs: Set<Int32> = [])
    }

    private var state: State = .idle
    private var desktopGesture: DesktopGesture?
    private let configuration: GestureConfiguration
    private let smoothingAlpha = 0.7

    init(configuration: GestureConfiguration) {
        self.configuration = configuration
    }

    private func debugLog(_ message: String) {
        #if DEBUG
        print("[Gesture] \(message)")
        #endif
    }

    mutating func consume(samples: [GestureTouchSample], at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> GestureTriggerAction? {
        let touches = normalized(samples)

        // Once a fifth contact joins, consume the entire sequence, including
        // staggered lifts. Its last four contacts are not a launcher tap.
        if var desktop = desktopGesture {
            if touches.isEmpty {
                desktopGesture = nil
                state = desktop.action == nil ? .idle : .cooldown(until: time + configuration.cooldownDuration)
                return desktop.action
            }
            desktop.update(touches, matchesRequired: configuration.requiredConsecutiveMatches)
            desktopGesture = desktop
            return nil
        }
        if configuration.isEnabled, configuration.fiveFingerDesktopEnabled,
           configuration.requiredFingerCount == 4, touches.count == 5 {
            var initial: [Int32: CGPoint] = [:]
            switch state {
            case .triggered:
                return nil
            case let .cooldown(until, _) where time < until:
                return nil
            case let .arming(_, _, _, _, metrics), let .tracking(_, _, _, _, _, _, metrics):
                // Include movement before a slightly late fifth finger.
                if time - metrics.startedAt < 0.25 { initial = metrics.initialPoints }
            default:
                break
            }
            var desktop = DesktopGesture(baseline: initial)
            desktop.update(touches, matchesRequired: configuration.requiredConsecutiveMatches)
            desktopGesture = desktop
            state = .idle
            return nil
        }

        switch state {
        case .idle, .cooldown:
            var heldIDs: Set<Int32> = []
            if case let .cooldown(until, previousIDs) = state {
                if time < until {
                    if configuration.tapEnabled && touches.count == configuration.requiredFingerCount {
                        state = .cooldown(until: until, heldIDs: Set(touches.map(\.id)))
                    } else if !previousIDs.isEmpty {
                        state = .cooldown(until: until)
                    }
                    return nil
                }
                state = .idle
                heldIDs = previousIDs
            }
            guard touches.count == configuration.requiredFingerCount else { return nil }
            let ids = Set(touches.map(\.id))
            let scale = scale(for: touches)
            let centroid = centroid(for: touches)
            state = .arming(
                ids: ids,
                startedAt: time,
                scales: [scale],
                centroids: [centroid],
                tapMetrics: TapMetrics(
                    initialPoints: Dictionary(uniqueKeysWithValues: touches.map { ($0.id, $0.point) }),
                    baselineScale: scale,
                    startedAt: time,
                    maxFingerMovement: 0,
                    maxScaleDeviation: 0,
                    beganDuringCooldown: ids == heldIDs
                )
            )
            debugLog("arming started scale=\(String(format: "%.3f", scale)) ids=\(ids.sorted().map(String.init).joined(separator: ","))")
            return nil

        case let .arming(ids, startedAt, scales, centroids, tapMetrics):
            if touches.isEmpty {
                if let action = tapAction(for: tapMetrics, endedAt: time) {
                    debugLog("tap recognized action=\(String(describing: action)) duration=\(String(format: "%.3f", time - tapMetrics.startedAt)) movement=\(String(format: "%.3f", tapMetrics.maxFingerMovement)) scaleDeviation=\(String(format: "%.3f", tapMetrics.maxScaleDeviation))")
                    state = .cooldown(until: time + configuration.cooldownDuration)
                    return action
                }
                state = .idle
                return nil
            }

            guard touches.count == configuration.requiredFingerCount else {
                if touches.count < configuration.requiredFingerCount,
                   let action = tapAction(for: tapMetrics, endedAt: time) {
                    debugLog("tap recognized action=\(String(describing: action)) on finger release")
                    state = .cooldown(until: time + configuration.cooldownDuration)
                    return action
                }
                state = .idle
                return nil
            }

            let currentIDs = Set(touches.map(\.id))
            guard currentIDs == ids else {
                let scale = scale(for: touches)
                let centroid = centroid(for: touches)
                state = .arming(
                    ids: currentIDs,
                    startedAt: time,
                    scales: [scale],
                    centroids: [centroid],
                    tapMetrics: TapMetrics(
                        initialPoints: Dictionary(uniqueKeysWithValues: touches.map { ($0.id, $0.point) }),
                        baselineScale: scale,
                        startedAt: time,
                        maxFingerMovement: 0,
                        maxScaleDeviation: 0
                    )
                )
                return nil
            }

            let updatedScales = appended(scales, value: scale(for: touches))
            let updatedCentroids = appended(centroids, value: centroid(for: touches))
            let updatedTapMetrics = updatedTapMetrics(from: tapMetrics, touches: touches)

            let baselineStartedAt = scales.isEmpty ? time : startedAt
            guard time - baselineStartedAt >= configuration.stableContactDuration else {
                state = .arming(
                    ids: ids,
                    startedAt: baselineStartedAt,
                    scales: updatedScales,
                    centroids: updatedCentroids,
                    tapMetrics: updatedTapMetrics
                )
                return nil
            }

            let baselineWindow = max(1, min(updatedScales.count, 2))
            let baselineScale = median(Array(updatedScales.prefix(baselineWindow)))
            guard baselineScale >= configuration.minimumBaselineScale else {
                // Retry only the pinch baseline. These are still the same
                // contacts, so their tap duration and cooldown flag must survive.
                state = .arming(ids: ids, startedAt: time, scales: [], centroids: [],
                                tapMetrics: updatedTapMetrics)
                return nil
            }

            let baselineCentroid = average(Array(updatedCentroids.prefix(baselineWindow)))
            let baselineRadii = radii(for: touches, around: baselineCentroid)

            state = .tracking(
                ids: ids,
                baselineScale: baselineScale,
                baselineCentroid: baselineCentroid,
                baselineRadii: baselineRadii,
                filteredScale: baselineScale,
                consecutiveMatches: 0,
                tapMetrics: updatedTapMetrics
            )
            debugLog("tracking baseline=\(String(format: "%.3f", baselineScale)) centroid=(\(String(format: "%.3f", baselineCentroid.x)),\(String(format: "%.3f", baselineCentroid.y)))")
            return nil

        case let .tracking(ids, baselineScale, baselineCentroid, baselineRadii, filteredScale, consecutiveMatches, tapMetrics):
            if touches.isEmpty {
                if let action = tapAction(for: tapMetrics, endedAt: time) {
                    state = .cooldown(until: time + configuration.cooldownDuration)
                    return action
                }
                state = .idle
                return nil
            }

            guard touches.count == configuration.requiredFingerCount else {
                if touches.count < configuration.requiredFingerCount,
                   let action = tapAction(for: tapMetrics, endedAt: time) {
                    debugLog("tap recognized action=\(String(describing: action)) on finger release")
                    state = .cooldown(until: time + configuration.cooldownDuration)
                    return action
                }
                state = .idle
                return nil
            }

            let currentIDs = Set(touches.map(\.id))
            guard currentIDs == ids else {
                let scale = scale(for: touches)
                let centroid = centroid(for: touches)
                state = .arming(
                    ids: currentIDs,
                    startedAt: time,
                    scales: [scale],
                    centroids: [centroid],
                    tapMetrics: TapMetrics(
                        initialPoints: Dictionary(uniqueKeysWithValues: touches.map { ($0.id, $0.point) }),
                        baselineScale: scale,
                        startedAt: time,
                        maxFingerMovement: 0,
                        maxScaleDeviation: 0
                    )
                )
                return nil
            }

            let currentScale = scale(for: touches)
            let smoothedScale = (filteredScale * smoothingAlpha) + (currentScale * (1 - smoothingAlpha))
            let scaleRatio = smoothedScale / baselineScale
            let currentCentroid = centroid(for: touches)
            let centroidDrift = distance(from: baselineCentroid, to: currentCentroid)
            let maxDrift = max(baselineScale * configuration.maximumCentroidDriftRatio, 0.04)
            let currentRadii = radii(for: touches, around: currentCentroid)
            let radialRatios = perFingerRadialRatios(currentRadii: currentRadii, baselineRadii: baselineRadii)
            let inwardFingerCount = radialRatios.filter { $0 <= configuration.openPerFingerRadiusRatio }.count
            let sortedRadialRatios = radialRatios.sorted()
            let leadingRatio = sortedRadialRatios.last ?? 1
            let supportingRatios = Array(sortedRadialRatios.dropLast())
            let supportingSpread = supportingRatios.isEmpty ? 0 : ((supportingRatios.max() ?? 1) - (supportingRatios.min() ?? 1))
            let leadingGap = leadingRatio - (supportingRatios.max() ?? leadingRatio)
            let updatedTapMetrics = updatedTapMetrics(from: tapMetrics, touches: touches)

            let action: GestureTriggerAction?
            if centroidDrift <= maxDrift,
               scaleRatio <= configuration.openTriggerScaleRatio,
               inwardFingerCount >= configuration.minimumOpenParticipatingFingerCount {
                action = .open
            } else if configuration.closeOnPinchOutEnabled,
                      centroidDrift <= maxDrift,
                      scaleRatio >= configuration.closeTriggerScaleRatio,
                      leadingRatio >= configuration.closeLeadingFingerRadiusRatio,
                      leadingGap >= configuration.minimumCloseLeadingGap,
                      supportingSpread <= configuration.maximumCloseSupportingSpread {
                action = .close
            } else {
                action = nil
            }

            let nextMatches = action == nil ? 0 : (consecutiveMatches + 1)

            if nextMatches >= configuration.requiredConsecutiveMatches {
                if let action {
                    debugLog("trigger action=\(String(describing: action)) scaleRatio=\(String(format: "%.3f", scaleRatio)) centroidDrift=\(String(format: "%.3f", centroidDrift)) inwardCount=\(inwardFingerCount) leadingRatio=\(String(format: "%.3f", leadingRatio)) leadingGap=\(String(format: "%.3f", leadingGap)) supportingSpread=\(String(format: "%.3f", supportingSpread))")
                }
                state = .triggered
                return action
            }

            state = .tracking(
                ids: ids,
                baselineScale: baselineScale,
                baselineCentroid: baselineCentroid,
                baselineRadii: baselineRadii,
                filteredScale: smoothedScale,
                consecutiveMatches: nextMatches,
                tapMetrics: updatedTapMetrics
            )
            return nil

        case .triggered:
            if touches.count < configuration.requiredFingerCount {
                state = .cooldown(until: time + configuration.cooldownDuration)
            }
            return nil
        }
    }

    private func normalized(_ samples: [GestureTouchSample]) -> [GestureTouchSample] {
        samples.sorted { lhs, rhs in lhs.id < rhs.id }
    }

    private func scale(for touches: [GestureTouchSample]) -> Double {
        guard touches.count > 1 else { return 0 }
        var distances: [Double] = []
        distances.reserveCapacity((touches.count * (touches.count - 1)) / 2)

        for index in touches.indices {
            for otherIndex in touches.indices where otherIndex > index {
                distances.append(distance(from: touches[index].point, to: touches[otherIndex].point))
            }
        }
        return median(distances)
    }

    private func centroid(for touches: [GestureTouchSample]) -> CGPoint {
        let total = touches.reduce(CGPoint.zero) { partial, touch in
            CGPoint(x: partial.x + touch.point.x, y: partial.y + touch.point.y)
        }
        let divisor = CGFloat(max(touches.count, 1))
        return CGPoint(x: total.x / divisor, y: total.y / divisor)
    }

    private func radii(for touches: [GestureTouchSample], around centroid: CGPoint) -> [Int32: Double] {
        Dictionary(uniqueKeysWithValues: touches.map { touch in
            (touch.id, distance(from: touch.point, to: centroid))
        })
    }

    private func perFingerRadialRatios(currentRadii: [Int32: Double], baselineRadii: [Int32: Double]) -> [Double] {
        currentRadii.compactMap { id, currentRadius in
            guard let baselineRadius = baselineRadii[id] else { return nil }
            return currentRadius / max(baselineRadius, 0.0001)
        }
    }

    private func updatedTapMetrics(from metrics: TapMetrics, touches: [GestureTouchSample]) -> TapMetrics {
        var updated = metrics
        let currentScale = scale(for: touches)
        let scaleDeviation = abs((currentScale / max(metrics.baselineScale, 0.0001)) - 1)
        let maxMovement = touches.reduce(0.0) { partial, touch in
            guard let initialPoint = metrics.initialPoints[touch.id] else { return partial }
            return max(partial, distance(from: touch.point, to: initialPoint))
        }
        updated.maxScaleDeviation = max(metrics.maxScaleDeviation, scaleDeviation)
        updated.maxFingerMovement = max(metrics.maxFingerMovement, maxMovement)
        return updated
    }

    private func tapAction(for metrics: TapMetrics, endedAt time: TimeInterval) -> GestureTriggerAction? {
        // A pinch can start from fingers already in place, but the end of a
        // longer hold must not become a fresh tap when the cooldown expires.
        guard configuration.tapEnabled, !metrics.beganDuringCooldown else { return nil }
        let duration = time - metrics.startedAt
        guard duration <= configuration.tapMaxDuration else {
            debugLog("tap rejected reason=duration duration=\(String(format: "%.3f", duration)) limit=\(String(format: "%.3f", configuration.tapMaxDuration)) movement=\(String(format: "%.3f", metrics.maxFingerMovement)) scaleDeviation=\(String(format: "%.3f", metrics.maxScaleDeviation))")
            return nil
        }
        guard metrics.maxFingerMovement <= configuration.tapMaxFingerMovement else {
            debugLog("tap rejected reason=movement duration=\(String(format: "%.3f", duration)) movement=\(String(format: "%.3f", metrics.maxFingerMovement)) limit=\(String(format: "%.3f", configuration.tapMaxFingerMovement)) scaleDeviation=\(String(format: "%.3f", metrics.maxScaleDeviation))")
            return nil
        }
        guard metrics.maxScaleDeviation <= configuration.tapMaxScaleDeviation else {
            debugLog("tap rejected reason=scaleDeviation duration=\(String(format: "%.3f", duration)) movement=\(String(format: "%.3f", metrics.maxFingerMovement)) scaleDeviation=\(String(format: "%.3f", metrics.maxScaleDeviation)) limit=\(String(format: "%.3f", configuration.tapMaxScaleDeviation))")
            return nil
        }
        return configuration.tapTogglesWindow ? .toggle : .open
    }

    private func average(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let total = points.reduce(CGPoint.zero) { partial, point in
            CGPoint(x: partial.x + point.x, y: partial.y + point.y)
        }
        let divisor = CGFloat(points.count)
        return CGPoint(x: total.x / divisor, y: total.y / divisor)
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }

    private func distance(from lhs: CGPoint, to rhs: CGPoint) -> Double {
        let dx = Double(lhs.x - rhs.x)
        let dy = Double(lhs.y - rhs.y)
        return sqrt((dx * dx) + (dy * dy))
    }

    private func appended<T>(_ values: [T], value: T, limit: Int = 6) -> [T] {
        let suffixCount = max(limit - 1, 0)
        return Array(values.suffix(suffixCount)) + [value]
    }
}

/// Compare distances between matching contacts so translation and rotation
/// alone cannot trigger Show Desktop. Emit a single direction on release.
private struct DesktopGesture {
    var baseline: [Int32: CGPoint]
    private(set) var action: GestureTriggerAction?
    private var matches = 0

    init(baseline: [Int32: CGPoint]) {
        self.baseline = baseline
    }

    mutating func update(_ touches: [GestureTouchSample], matchesRequired: Int) {
        guard action == nil else { return }
        let common = touches.compactMap { touch in
            baseline[touch.id].map { (start: $0, end: touch.point) }
        }
        // One contact can lift early. Rebase after a change of contact IDs.
        guard common.count >= 4 else {
            matches = 0
            if touches.count == 5 {
                baseline = Dictionary(touches.map { ($0.id, $0.point) }, uniquingKeysWith: { first, _ in first })
            }
            return
        }

        var expanded = 0
        var contracted = 0
        var pairs = 0
        var initialDistance = 0.0
        var delta = 0.0
        for (index, a) in common.enumerated() {
            for b in common.dropFirst(index + 1) {
                let before = hypot(a.start.x - b.start.x, a.start.y - b.start.y)
                let after = hypot(a.end.x - b.end.x, a.end.y - b.end.y)
                initialDistance += before
                delta += after - before
                pairs += 1
                let threshold = max(0.012, before * 0.055)
                if after - before > threshold { expanded += 1 }
                if before - after > threshold { contracted += 1 }
            }
        }

        // Require a majority of pairs to move together. Absolute floors in
        // normalized coordinates reject jitter when fingers start close together.
        let minimum = max(initialDistance * 0.09, Double(pairs) * 0.019)
        if delta > minimum && expanded * 2 > pairs {
            matches = max(0, matches) + 1
        } else if delta < -minimum && contracted * 2 > pairs {
            matches = min(0, matches) - 1
        } else {
            matches = 0
        }
        if abs(matches) >= matchesRequired {
            action = matches > 0 ? .showDesktop : .restoreWindows
        }
    }
}
