import XCTest
import UserNotifications

@MainActor
final class EngineMigrationReminderTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let name = "EngineMigrationReminderTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    func testSupportedInstallationDoesNotEnrollOnLaterLaunch() async {
        let defaults = isolatedDefaults()
        _ = EngineMigrationReminder(defaults: defaults, needsMigration: false)
        let reminder = EngineMigrationReminder(defaults: defaults, needsMigration: true)
        await reminder.afterDismissal(canPresent: { true }, authorizationStatus: {
            XCTFail("Already supported on upgrade")
            return .authorized
        }, deliver: { XCTFail("Unexpected delivery") })
    }

    func testDeveloperRequestReplaysOnNextEligibleDismissalOnly() async {
        let defaults = isolatedDefaults()
        let reminder = EngineMigrationReminder(defaults: defaults, needsMigration: false)
        var deliveries = 0
        reminder.requestTestOnDismissal()
        reminder.requestTestOnDismissal()
        XCTAssertFalse(defaults.bool(forKey: EngineMigrationReminder.pendingKey))

        await reminder.afterDismissal(canPresent: { false }, authorizationStatus: {
            XCTFail("Settings or launcher still visible")
            return .authorized
        }, deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 0)

        for _ in 0..<2 {
            await reminder.afterDismissal(canPresent: { true }, authorizationStatus: { .authorized },
                                          deliver: { deliveries += 1 })
        }
        XCTAssertEqual(deliveries, 1)
        reminder.requestTestOnDismissal()
        await reminder.afterDismissal(canPresent: { true }, authorizationStatus: { .authorized },
                                      deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 2)
    }

    func testReopenWhileReadingSettingsDoesNotPromptForPermission() async {
        let reminder = EngineMigrationReminder(defaults: isolatedDefaults(), needsMigration: true)
        var hidden = true
        await reminder.afterDismissal(canPresent: { hidden }, authorizationStatus: {
            hidden = false
            return .notDetermined
        }, requestAuthorization: {
            XCTFail("The launcher reopened before the permission prompt")
            return false
        }, deliver: { XCTFail("The launcher is visible") })

        hidden = true
        var deliveries = 0
        await reminder.afterDismissal(canPresent: { hidden }, authorizationStatus: { .notDetermined },
                                      requestAuthorization: { true }, deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 1)
    }

    func testReopenDuringAuthorizationDefersDeliveryUntilNextDismissal() async {
        let defaults = isolatedDefaults()
        let reminder = EngineMigrationReminder(defaults: defaults, needsMigration: true)
        var hidden = true
        var deliveries = 0
        await reminder.afterDismissal(canPresent: { hidden }, authorizationStatus: { .notDetermined }, requestAuthorization: {
            hidden = false
            return true
        }, deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 0)

        hidden = true
        await reminder.afterDismissal(canPresent: { hidden }, authorizationStatus: { .authorized }, deliver: { deliveries += 1 })
        let nextLaunch = EngineMigrationReminder(defaults: defaults, needsMigration: true)
        await nextLaunch.afterDismissal(canPresent: { true }, authorizationStatus: { .authorized }, deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 1)
    }

    func testDeniedOrFailedRequestCanRetryAndOverlappingDismissalsDoNotDuplicateIt() async {
        let reminder = EngineMigrationReminder(defaults: isolatedDefaults(), needsMigration: true)
        var deliveries = 0
        await reminder.afterDismissal(canPresent: { true }, authorizationStatus: { .denied }, deliver: { XCTFail("Denied") })
        await reminder.afterDismissal(canPresent: { true }, authorizationStatus: { .authorized }, deliver: { throw CancellationError() })
        await reminder.afterDismissal(canPresent: { true }, authorizationStatus: {
            await reminder.afterDismissal(canPresent: { true }, authorizationStatus: { .authorized }, deliver: { deliveries += 1 })
            return .authorized
        }, deliver: { deliveries += 1 })
        XCTAssertEqual(deliveries, 1)
    }
}
