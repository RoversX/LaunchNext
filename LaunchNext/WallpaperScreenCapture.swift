import AppKit
import Combine
import LaunchNextWallpaperCore
import ScreenCaptureKit
import SwiftUI

extension Notification.Name {
    static let wallpaperCapturePermissionChanged = Notification.Name("wallpaperCapturePermissionChanged")
}

@MainActor
final class WallpaperCaptureAccess: ObservableObject {
    static let shared = WallpaperCaptureAccess()
    @Published private(set) var isGranted = CGPreflightScreenCaptureAccess()

    func refresh() {
        let granted = CGPreflightScreenCaptureAccess()
        guard granted != isGranted else { return }
        isGranted = granted
        NotificationCenter.default.post(name: .wallpaperCapturePermissionChanged, object: nil)
    }
}

enum WallpaperCaptureError: Error {
    case permissionRequired
    case wallpaperWindowUnavailable
}

/// Single-frame capture only. The caller owns retries, caching and cancellation.
@MainActor
enum WallpaperScreenCapture {
    private static var diagnosticAttempt = 0
    static func capture(displayID: CGDirectDisplayID, maximumPixels: Int = WallpaperImageRenderer.maximumPixelCount) async throws -> CGImage {
        diagnosticAttempt += 1
        let attempt = diagnosticAttempt
        WallpaperDiagnostics.record("capture.request attempt=\(attempt) display=\(displayID) budget=\(maximumPixels)")
        WallpaperCaptureAccess.shared.refresh()
        guard WallpaperCaptureAccess.shared.isGranted else {
            WallpaperDiagnostics.record("capture.denied attempt=\(attempt)")
            throw WallpaperCaptureError.permissionRequired
        }
        do {
            let image = try await captureAuthorizedWallpaper(displayID: displayID, maximumPixels: maximumPixels, attempt: attempt)
            WallpaperDiagnostics.record("capture.success attempt=\(attempt)")
            return image
        } catch {
            let captureError = error as NSError
            WallpaperDiagnostics.record("capture.failed attempt=\(attempt) code=\(captureError.code) cancelled=\(Task.isCancelled)")
            if captureError.domain == SCStreamErrorDomain,
               captureError.code == SCStreamError.Code.userDeclined.rawValue {
                // Access can be revoked between preflight and the capture call.
                // Do not run the transient-window retry loop after a denial.
                throw WallpaperCaptureError.permissionRequired
            }
            throw error
        }
    }

    private static func captureAuthorizedWallpaper(displayID: CGDirectDisplayID, maximumPixels: Int, attempt: Int) async throws -> CGImage {
        try Task.checkCancellation()
        let displayBounds = CGDisplayBounds(displayID)
        guard displayBounds.width > 0, displayBounds.height > 0 else {
            throw WallpaperCaptureError.wallpaperWindowUnavailable
        }
        WallpaperDiagnostics.record("capture.enumerate attempt=\(attempt) display=\(displayID)")
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        let matches = content.windows.filter { window in
            let owner = window.owningApplication?.bundleIdentifier
            let title = (window.title ?? "").lowercased()
            guard (owner == "com.apple.WindowManager" && title == "wallpaper")
                    || (owner == "com.apple.dock" && title.hasPrefix("wallpaper")) else { return false }
            let intersection = window.frame.intersection(displayBounds)
            return !intersection.isNull
                && intersection.width * intersection.height / (displayBounds.width * displayBounds.height) >= 0.95
                && intersection.width * intersection.height / (window.frame.width * window.frame.height) >= 0.95
        }
        guard matches.count == 1, let window = matches.first else {
            WallpaperDiagnostics.record("capture.windowUnavailable display=\(displayID) matches=\(matches.count)")
            throw WallpaperCaptureError.wallpaperWindowUnavailable
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let size = WallpaperImageRenderer.outputSize(for: CGSize(
            width: filter.contentRect.width * scale, height: filter.contentRect.height * scale
        ), maximumPixels: maximumPixels)
        guard size.width > 0, size.height > 0 else { throw WallpaperCaptureError.wallpaperWindowUnavailable }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.preservesAspectRatio = true
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.includeChildWindows = false
        WallpaperDiagnostics.record("capture.screenshotAPI attempt=\(attempt) display=\(displayID)")
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try Task.checkCancellation()
        return image
    }
}

enum WallpaperCaptureStatus {
    case checking, readable, authorized, needsPermission
}

/// Observes the desktop only while a wallpaper permission control needs it.
@MainActor
final class WallpaperPermissionProbe: ObservableObject {
    @Published private(set) var staticImageIsReadable: Bool?
    private var monitor: WallpaperContextMonitor?
    private var check: Task<Void, Never>?
    private var pendingGuide: WallpaperGuideSource?

    func setActive(_ active: Bool) {
        if active {
            guard monitor == nil else { return }
            monitor = WallpaperContextMonitor { [weak self] _ in self?.refresh() }
            refresh()
        } else {
            monitor = nil
            check?.cancel()
            check = nil
            pendingGuide = nil
            staticImageIsReadable = nil
        }
    }

    func openGuideIfNeeded(from source: WallpaperGuideSource) {
        guard monitor != nil else { return }
        pendingGuide = source
        refresh()
    }

    func refresh() {
        guard let monitor else { return }
        check?.cancel()
        staticImageIsReadable = nil
        let access = WallpaperCaptureAccess.shared
        access.refresh()
        guard let screen = AppDelegate.shared?.launchpadWindow?.screen ?? NSScreen.main else {
            pendingGuide = nil
            return
        }
        let desktopImageURL = NSWorkspace.shared.desktopImageURL(for: screen)
        monitor.watchSource(desktopImageURL)
        check = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let readable = await BackgroundImageController.canReadStaticWallpaper(for: screen, desktopImageURL: desktopImageURL)
            guard !Task.isCancelled, let self else { return }
            self.staticImageIsReadable = readable
            if let source = self.pendingGuide {
                self.pendingGuide = nil
                if !readable { AppDelegate.shared?.openWallpaperPermissionGuide(from: source) }
            }
        }
    }
}

struct WallpaperCaptureStatusReader<Content: View>: View {
    let isNeeded: Bool
    let presetApplied: Bool
    @ViewBuilder let content: (WallpaperCaptureStatus) -> Content
    @ObservedObject private var access = WallpaperCaptureAccess.shared
    @StateObject private var probe = WallpaperPermissionProbe()

    private var status: WallpaperCaptureStatus {
        guard isNeeded else { return .checking }
        if probe.staticImageIsReadable == true { return .readable }
        if access.isGranted { return .authorized }
        return probe.staticImageIsReadable == nil ? .checking : .needsPermission
    }

    var body: some View {
        content(status)
            .environmentObject(probe)
            .onChange(of: isNeeded, initial: true) { _, needed in probe.setActive(needed) }
            .onDisappear { probe.setActive(false) }
            .onChange(of: presetApplied) { _, applied in
                if applied && isNeeded { probe.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                probe.refresh()
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
                probe.refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === AppDelegate.shared?.launchpadWindow else { return }
                probe.refresh()
            }
    }
}

struct WallpaperCapturePermissionView: View {
    @ObservedObject var appStore: AppStore

    let status: WallpaperCaptureStatus

    var body: some View {
        switch status {
        case .checking:
            EmptyView()
        case .readable, .authorized:
            Label(appStore.localized(status == .readable ? .wallpaperCaptureStatic : .wallpaperCaptureGranted),
                  systemImage: "checkmark.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .needsPermission:
            WallpaperPermissionRow(title: appStore.localized(.wallpaperCaptureRequired),
                                   detail: appStore.localized(.wallpaperCaptureHint),
                                   buttonTitle: appStore.localized(.wallpaperCaptureOpenSettings))
        }
    }
}

private struct WallpaperPermissionRow: View {
    let title: String
    let detail: String
    let buttonTitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "macwindow.badge.plus")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 28, height: 30)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    description
                    Spacer(minLength: 4)
                    settingsButton
                }
                VStack(alignment: .leading, spacing: 8) {
                    description
                    settingsButton
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var settingsButton: some View {
        WallpaperSettingsButton(title: buttonTitle).fixedSize()
    }
}

/// AppKit supplies the button's screen location for mouse and keyboard activation alike.
struct WallpaperSettingsButton: NSViewRepresentable {
    let title: String
    @EnvironmentObject private var probe: WallpaperPermissionProbe

    @MainActor final class Coordinator: NSObject {
        let probe: WallpaperPermissionProbe

        init(probe: WallpaperPermissionProbe) { self.probe = probe }

        @objc func openSettings(_ sender: NSButton) {
            guard let source = WallpaperGuideSource(button: sender) else { return }
            probe.openGuideIfNeeded(from: source)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(probe: probe) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.openSettings(_:)))
        button.bezelStyle = .rounded
        button.borderShape = .capsule
        button.alignment = .center
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) { button.title = title }
}
