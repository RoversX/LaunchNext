import CoreGraphics
import XCTest

final class GestureStateMachineTests: XCTestCase {
    private func contacts(_ count: Int, radius: Double = 0.18, firstID: Int = 0) -> [GestureTouchSample] {
        (0..<count).map { index in
            let angle = 2 * Double.pi * Double(index) / Double(count)
            let point = CGPoint(x: 0.5 + radius * cos(angle), y: 0.5 + radius * sin(angle))
            return GestureTouchSample(id: Int32(firstID + index), point: point)
        }
    }

    private func desktopMachine() -> GestureStateMachine {
        GestureStateMachine(configuration: GestureConfiguration(
            isEnabled: true, closeOnPinchOutEnabled: true, fiveFingerDesktopEnabled: true,
            tapEnabled: true, tapTogglesWindow: true
        ))
    }

    func testDesktopRequiresOptInAndDoesNotReplaceFiveFingerLauncher() {
        let config = GestureConfiguration(isEnabled: true, closeOnPinchOutEnabled: true)
        XCTAssertFalse(config.fiveFingerDesktopEnabled)
        var machine = GestureStateMachine(configuration: config)
        for (step, radius) in [0.18, 0.18, 0.25, 0.25].enumerated() {
            XCTAssertNil(machine.consume(samples: contacts(5, radius: radius), at: Double(step) * 0.04))
        }
        XCTAssertNil(machine.consume(samples: [], at: 0.2))

        let five = GestureConfiguration(isEnabled: true, fiveFingerDesktopEnabled: true, requiredFingerCount: 5)
        machine = GestureStateMachine(configuration: five)
        XCTAssertNil(machine.consume(samples: contacts(5), at: 0))
        XCTAssertNil(machine.consume(samples: contacts(5), at: 0.04))
        XCTAssertNil(machine.consume(samples: contacts(5, radius: 0.07), at: 0.05))
        XCTAssertEqual(machine.consume(samples: contacts(5, radius: 0.07), at: 0.06), .open)
    }

    func testDesktopDirectionIsEmittedOnceOnLift() {
        var machine = desktopMachine()
        let actions: [GestureTriggerAction] = [.showDesktop, .showDesktop, .restoreWindows, .restoreWindows]
        for (index, expected) in actions.enumerated() {
            let t = Double(index)
            let moved = contacts(5, radius: expected == .showDesktop ? 0.23 : 0.12)
            XCTAssertNil(machine.consume(samples: contacts(5), at: t))
            XCTAssertNil(machine.consume(samples: moved, at: t + 0.02))
            XCTAssertNil(machine.consume(samples: moved, at: t + 0.03))
            XCTAssertNil(machine.consume(samples: Array(moved.dropLast()), at: t + 0.04))
            XCTAssertNil(machine.consume(samples: Array(moved.prefix(3)), at: t + 0.05))
            XCTAssertEqual(machine.consume(samples: [], at: t + 0.06), expected)
            XCTAssertNil(machine.consume(samples: [], at: t + 0.07))
        }
    }

    func testFifthFingerCanJoinLateOrLiftEarly() {
        var machine = desktopMachine()
        XCTAssertNil(machine.consume(samples: Array(contacts(5).prefix(4)), at: 0))
        XCTAssertNil(machine.consume(samples: contacts(5, radius: 0.22), at: 0.02))
        XCTAssertNil(machine.consume(samples: Array(contacts(5, radius: 0.23).prefix(4)), at: 0.04))
        XCTAssertEqual(machine.consume(samples: [], at: 0.05), .showDesktop)
    }

    func testFiveFingerSwipeAndStaggeredReleaseDoNotTriggerTap() {
        var machine = desktopMachine()
        for step in 0...6 {
            let samples = contacts(5).map {
                GestureTouchSample(id: $0.id, point: CGPoint(x: $0.point.x + 0.02 * Double(step), y: $0.point.y))
            }
            XCTAssertNil(machine.consume(samples: samples, at: Double(step) / 100))
        }
        XCTAssertNil(machine.consume(samples: contacts(4), at: 0.07))
        XCTAssertNil(machine.consume(samples: [], at: 0.09))
        XCTAssertNil(machine.consume(samples: contacts(4), at: 0.10))
        XCTAssertEqual(machine.consume(samples: [], at: 0.12), .toggle)
    }

    func testDesktopIgnoresSingleMovingFingerAndOneFrameSpikes() {
        var machine = desktopMachine()
        var samples = contacts(5)
        XCTAssertNil(machine.consume(samples: samples, at: 0))
        samples[0] = GestureTouchSample(id: 0, point: CGPoint(x: 0.98, y: 0.5))
        XCTAssertNil(machine.consume(samples: samples, at: 0.01))
        XCTAssertNil(machine.consume(samples: samples, at: 0.02))
        XCTAssertNil(machine.consume(samples: contacts(5, radius: 0.25), at: 0.03))
        XCTAssertNil(machine.consume(samples: [], at: 0.04))
    }

    private func afterTap(_ count: Int) -> GestureStateMachine {
        let config = GestureConfiguration(isEnabled: true, tapEnabled: true, tapTogglesWindow: true,
                                          requiredFingerCount: count)
        var machine = GestureStateMachine(configuration: config)
        XCTAssertNil(machine.consume(samples: contacts(count), at: 0))
        XCTAssertEqual(machine.consume(samples: [], at: 0.01), .toggle)
        return machine
    }

    func testHoldAcrossCooldownDoesNotToggleAfterRepeatedSmallBaselines() {
        for count in [4, 5] {
            var machine = afterTap(count)
            let tight = contacts(count, radius: 0.04)
            for time in [0.11, 0.311, 0.35, 0.36, 0.40, 0.41] {
                XCTAssertNil(machine.consume(samples: tight, at: time))
            }
            XCTAssertNil(machine.consume(samples: [], at: 0.42))
            // The device can reuse the same IDs after a real lift.
            XCTAssertNil(machine.consume(samples: tight, at: 0.43))
            XCTAssertEqual(machine.consume(samples: [], at: 0.45), .toggle)
        }
    }

    func testStaggeredLiftOfHeldContactsIsNotATap() {
        var machine = afterTap(4)
        let held = contacts(4)
        for time in [0.20, 0.32, 0.36] {
            XCTAssertNil(machine.consume(samples: held, at: time))
        }
        XCTAssertNil(machine.consume(samples: Array(held.dropLast()), at: 0.39))
        XCTAssertNil(machine.consume(samples: [], at: 0.40))
    }

    func testNewContactsCanTapAtEndOfCooldownWithoutAnEmptyFrame() {
        var machine = afterTap(4)
        XCTAssertNil(machine.consume(samples: contacts(4), at: 0.309))
        XCTAssertNil(machine.consume(samples: contacts(4, firstID: 8), at: 0.31))
        XCTAssertEqual(machine.consume(samples: [], at: 0.33), .toggle)
    }

    func testFingersPlacedDuringCooldownCanStillPinch() {
        for count in [4, 5] {
            var machine = afterTap(count)
            for time in [0.24, 0.32, 0.36] {
                XCTAssertNil(machine.consume(samples: contacts(count), at: time))
            }
            let pinch = contacts(count, radius: 0.07)
            XCTAssertNil(machine.consume(samples: pinch, at: 0.37))
            XCTAssertEqual(machine.consume(samples: pinch, at: 0.38), .open)
            XCTAssertNil(machine.consume(samples: [], at: 0.39))
        }
    }

    func testPinchCanRecoverFromASmallBaselineWithoutLifting() {
        var machine = afterTap(4)
        for time in [0.20, 0.32, 0.36] {
            XCTAssertNil(machine.consume(samples: contacts(4, radius: 0.04), at: time))
        }
        XCTAssertNil(machine.consume(samples: contacts(4), at: 0.37))
        XCTAssertNil(machine.consume(samples: contacts(4), at: 0.41))
        let pinch = contacts(4, radius: 0.07)
        XCTAssertNil(machine.consume(samples: pinch, at: 0.42))
        XCTAssertEqual(machine.consume(samples: pinch, at: 0.43), .open)
        XCTAssertNil(machine.consume(samples: [], at: 0.44))
    }
}
