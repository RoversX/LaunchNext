import Foundation
import UserNotifications

/// Remembers which installations still needed the renderer migration on their
/// first GUI launch after the update. A backup from another Mac cannot opt in.
@MainActor
final class EngineMigrationReminder {
    static let pendingKey = "engineMigrationReminderPending.v1"
    nonisolated static let category = "launchnext.engine-migration"
    nonisolated static let switchAction = "launchnext.engine-migration.switch"

    private let defaults: UserDefaults
    private var isDelivering = false
    private var testRequested = false

    init(defaults: UserDefaults = .standard, needsMigration: Bool) {
        self.defaults = defaults
        if defaults.object(forKey: Self.pendingKey) == nil || (defaults.bool(forKey: Self.pendingKey) && !needsMigration) {
            defaults.set(needsMigration, forKey: Self.pendingKey)
        }
    }

    func requestTestOnDismissal() {
        testRequested = true
    }

    func afterDismissal(
        canPresent: () -> Bool,
        authorizationStatus: @MainActor () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        requestAuthorization: @MainActor () async throws -> Bool = {
            try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        },
        deliver: @MainActor () async throws -> Void
    ) async {
        guard testRequested || defaults.bool(forKey: Self.pendingKey), !isDelivering, canPresent() else { return }
        isDelivering = true
        defer { isDelivering = false }
        do {
            switch await authorizationStatus() {
            case .notDetermined:
                // Looking up permission can outlast the dismissal that started this request.
                guard canPresent(), try await requestAuthorization() else { return }
            case .authorized, .provisional, .ephemeral:
                break
            default:
                return
            }
            guard canPresent() else { return }
            try await deliver()
            testRequested = false
            defaults.set(false, forKey: Self.pendingKey)
        } catch {
            // Retry on a later dismissal if the notification service was unavailable.
        }
    }
}
