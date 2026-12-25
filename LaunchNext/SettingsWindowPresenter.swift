import AppKit
import SwiftUI

/// Shows Settings in its own movable window instead of a sheet that is
/// pinned to the middle of the launcher. The window can be dragged anywhere
/// (by its title bar or background), so the launcher stays visible while
/// layout settings are being changed. Its position is remembered.
@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowPresenter()

    private var window: NSWindow?
    private weak var appStore: AppStore?
    private var isClosingProgrammatically = false

    func update(isPresented: Bool, appStore: AppStore) {
        if isPresented {
            show(appStore: appStore)
        } else {
            close()
        }
    }

    private func show(appStore: AppStore) {
        self.appStore = appStore
        if let window {
            raise(window)
            return
        }

        let hosting = NSHostingController(rootView: SettingsWindowRoot(appStore: appStore))
        // Frameless, like the old sheet: no title bar, no close/minimize/zoom
        // buttons (Settings has its own close button) and no "Untitled" title.
        let window = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = hosting
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        if let contentView = window.contentView {
            contentView.wantsLayer = true
            contentView.layer?.cornerRadius = 16
            contentView.layer?.cornerCurve = .continuous
            contentView.layer?.masksToBounds = true
        }
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.delegate = self
        window.setContentSize(NSSize(width: 900, height: 680))
        window.contentMinSize = NSSize(width: 820, height: 640)

        if !window.setFrameUsingName("LaunchNextSettingsWindow") {
            let screen = AppDelegate.shared?.launchpadWindow?.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let size = window.frame.size
                window.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2,
                                              y: visible.midY - size.height / 2))
            }
        }
        window.setFrameAutosaveName("LaunchNextSettingsWindow")

        self.window = window
        raise(window)
    }

    /// Keep Settings one level above the launcher. The launcher changes its
    /// level (covering the menu bar, or dropping below an open/save panel), so
    /// this is called again whenever that happens.
    func syncLevel() {
        guard let window else { return }
        let launcherLevel = AppDelegate.shared?.launchpadWindow?.level ?? .floating
        let target = NSWindow.Level(rawValue: launcherLevel.rawValue + 1)
        if window.level != target {
            window.level = target
        }
    }

    private func raise(_ window: NSWindow) {
        syncLevel()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func close() {
        guard let window else { return }
        isClosingProgrammatically = true
        window.close()
        isClosingProgrammatically = false
        self.window = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosingProgrammatically else { return }
        window = nil
        if appStore?.isSetting == true {
            appStore?.isSetting = false
        }
        // Give focus back to the launcher.
        AppDelegate.shared?.launchpadWindow?.makeKeyAndOrderFront(nil)
    }
}

/// A borderless window can't become key by default; Settings needs to so
/// its text fields and shortcuts work.
private final class SettingsPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// Settings plus a strip along the top edge that drags the window, since a
/// frameless window has no title bar to grab. The strip stops short of the
/// close button on the right.
private struct SettingsWindowRoot: View {
    @ObservedObject var appStore: AppStore

    var body: some View {
        SettingsView(appStore: appStore)
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 26)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                    .padding(.trailing, 90)
            }
    }
}
