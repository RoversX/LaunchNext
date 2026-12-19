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

    func testBalancedFourFingerSpreadClosesOnceWhenEnabled() {
        for enabled in [true, false] {
            let config = GestureConfiguration(isEnabled: true, closeOnPinchOutEnabled: enabled)
            var machine = GestureStateMachine(configuration: config)
            XCTAssertNil(machine.consume(samples: contacts(4), at: 0))
            XCTAssertNil(machine.consume(samples: contacts(4), at: 0.04))
            let actions = (1...12).compactMap { step in
                machine.consume(samples: contacts(4, radius: 0.18 + 0.006 * Double(step)),
                                at: 0.04 + 0.01 * Double(step))
            }
            XCTAssertEqual(actions, enabled ? [.close] : [])
        }
    }

    func testParallelSwipeWithSmallExpansionDoesNotClose() {
        let config = GestureConfiguration(isEnabled: true, closeOnPinchOutEnabled: true)
        var machine = GestureStateMachine(configuration: config)
        for step in 0...15 {
            let samples = contacts(4, radius: 0.18 + 0.0008 * Double(step)).map {
                GestureTouchSample(id: $0.id, point: CGPoint(x: $0.point.x + 0.008 * Double(step), y: $0.point.y))
            }
            XCTAssertNil(machine.consume(samples: samples, at: Double(step) / 100))
        }
    }
}
