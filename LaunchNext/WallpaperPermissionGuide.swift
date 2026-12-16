import AppKit
import Combine
import SwiftUI

/// A temporary drag source beside System Settings. All permission decisions
/// remain in the system's Screen Recording pane.
@MainActor
final class WallpaperPermissionGuide: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var flight: WallpaperGuideFlight?
    private var tracking: Task<Void, Never>?

    func prepare(_ source: WallpaperGuideSource, animate: Bool) {
        dismiss()
        guard source.image != nil, animate, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let flight = WallpaperGuideFlight(source: source)
        self.flight = flight
        flight.orderFrontRegardless()
    }

    func open(title: String, instructions: String, closeLabel: String, source: WallpaperGuideSource) -> Bool {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        guard NSWorkspace.shared.open(url) else {
            dismiss()
            return false
        }

        let presentation = WallpaperGuidePresentation()
        let card = NSHostingView(rootView: WallpaperGuideCard(
            title: title, instructions: instructions, closeLabel: closeLabel, presentation: presentation,
            icon: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath),
            close: { [weak self] in self?.dismiss() }
        ))
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: card.fittingSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = title
        panel.contentView = card
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        self.panel = panel
        tracking = Task { await track(panel, presentation: presentation, source: source) }
        return true
    }

    func dismiss() {
        tracking?.cancel()
        tracking = nil
        flight?.close()
        flight = nil
        panel?.delegate = nil
        panel?.close()
        panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        panel = nil
        dismiss()
    }

    private func track(_ panel: NSPanel, presentation: WallpaperGuidePresentation, source: WallpaperGuideSource) async {
        let clock = ContinuousClock()
        let began = clock.now
        var settingsWasActive = false
        let start = CGPoint(x: source.frame.midX, y: source.frame.midY)
        var lastFrame: CGRect?
        var lastCheck: ContinuousClock.Instant?
        while !Task.isCancelled {
            let access = WallpaperCaptureAccess.shared
            if lastCheck.map({ clock.now - $0 >= .seconds(1) }) ?? true {
                access.refresh()
                lastCheck = clock.now
            }
            if access.isGranted || clock.now - began > .seconds(180) { break }

            if let app = NSWorkspace.shared.frontmostApplication,
               app.bundleIdentifier == "com.apple.systempreferences" {
                settingsWasActive = true
                let frame = Self.settingsWindowFrame(pid: app.processIdentifier)
                if lastFrame != nil && frame == nil && panel.isVisible { break }
                if let frame, let screen = Self.screen(containing: frame) {
                    // Moving out of the Dock can expose several intermediate Settings frames.
                    let stable = lastFrame?.integral == frame.integral
                    lastFrame = frame
                    if !stable && !panel.isVisible && clock.now - began < .seconds(2) {
                        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        continue
                    }
                    let placement = WallpaperGuidePlacement(window: frame, panelSize: panel.frame.size, visibleFrame: screen.visibleFrame)
                    await place(panel, presentation: presentation, placement: placement, source: source)
                } else if clock.now - began > .seconds(1),
                          let screen = NSScreen.screens.first(where: { $0.frame.contains(start) }) ?? NSScreen.main {
                    let placement = WallpaperGuidePlacement(window: nil, panelSize: panel.frame.size, visibleFrame: screen.visibleFrame)
                    await place(panel, presentation: presentation, placement: placement, source: source)
                }
            } else if settingsWasActive || clock.now - began > .seconds(8) {
                break
            }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
        }
        if !Task.isCancelled { dismiss() }
    }

    private static func settingsWindowFrame(pid: pid_t) -> CGRect? {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        // WindowServer supplies top-left coordinates relative to the primary display.
        let frames = windows.compactMap { window -> CGRect? in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.width >= 300, frame.height >= 200 else { return nil }
            return CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                          width: frame.width, height: frame.height)
        }
        return frames.max { $0.width * $0.height < $1.width * $1.height }
    }

    private static func screen(containing window: CGRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let r = screen.frame.intersection(window)
            return r.isNull ? 0 : r.width * r.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }
    }

    private func place(_ panel: NSPanel, presentation: WallpaperGuidePresentation, placement: WallpaperGuidePlacement,
                       source: WallpaperGuideSource) async {
        if presentation.direction != placement.direction { presentation.direction = placement.direction }
        let target = placement.origin
        if panel.isVisible {
            if panel.frame.origin != target { panel.setFrameOrigin(target) }
            return
        }
        panel.setFrameOrigin(target)
        let useMotion = flight != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if useMotion, let flight, let card = panel.contentView,
           let image = WallpaperGuideSource.snapshot(of: card) {
            await flight.fly(from: source.frame, to: panel.frame, image: image)
        }
        guard !Task.isCancelled else { return }
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" else {
            dismiss()
            return
        }
        panel.orderFrontRegardless()
        flight?.close()
        flight = nil
        if useMotion { presentation.landings += 1 }
    }
}

@MainActor
private final class WallpaperGuidePresentation: ObservableObject {
    @Published var landings = 0
    @Published var direction = WallpaperGuidePlacement.Direction.left
}

private struct WallpaperGuideCard: View {
    let title: String
    let instructions: String
    let closeLabel: String
    @ObservedObject var presentation: WallpaperGuidePresentation
    let icon: NSImage
    let close: () -> Void
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private static let shadowInset: CGFloat = 10
    private static let inset: CGFloat = 16
    private static let rowHeight: CGFloat = 52
    private static let iconSide: CGFloat = 38

    var body: some View {
        let direction = presentation.direction
        let pointsLeft = direction == .left
        let shape = WallpaperGuideBubble(direction: direction)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .font(.system(size: 15, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: closeLabel))
            }
            Text(verbatim: instructions)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: Self.iconSide, height: Self.iconSide)
                Text(verbatim: "LaunchNext")
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                Image(systemName: pointsLeft ? "arrow.left" : "arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tint)
                    .keyframeAnimator(initialValue: CGFloat.zero, trigger: presentation.landings) { arrow, offset in
                        arrow.offset(x: pointsLeft ? -offset : 0, y: pointsLeft ? 0 : -offset)
                    } keyframes: { _ in
                        CubicKeyframe(6, duration: 0.14)
                        SpringKeyframe(0, duration: 0.48, spring: .bouncy)
                    }
            }
            .padding(.leading, 9)
            .padding(.trailing, 13)
            .frame(height: Self.rowHeight)
            .background {
                let row = RoundedRectangle(cornerRadius: 12, style: .continuous)
                row.fill(Color.accentColor.opacity(hovered ? 0.18 : 0.09))
                    .overlay { row.strokeBorder(Color.accentColor.opacity(hovered ? 0.46 : 0.22)) }
            }
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
            .accessibilityElement(children: .combine)
            .padding(.top, 3)
        }
        .padding(Self.inset)
        .frame(width: 266)
        .background {
            shape.fill(.regularMaterial)
                .overlay { shape.stroke(.white.opacity(scheme == .dark ? 0.18 : 0.66), lineWidth: 1) }
                .shadow(color: .black.opacity(0.19), radius: 6, y: 2)
        }
        .padding(Self.shadowInset)
    }
}

/// Align the tip with the drag row and keep it inside the panel's shadow margin.
private struct WallpaperGuideBubble: Shape {
    let direction: WallpaperGuidePlacement.Direction

    func path(in rect: CGRect) -> Path {
        let body = RoundedRectangle(cornerRadius: 19, style: .continuous).path(in: rect)
        let tip = Path { path in
            if direction == .up {
                path.move(to: CGPoint(x: rect.midX - 10, y: rect.minY + 1))
                path.addLine(to: CGPoint(x: rect.midX, y: rect.minY - 7))
                path.addLine(to: CGPoint(x: rect.midX + 10, y: rect.minY + 1))
            } else {
                let y = rect.maxY - 42
                path.move(to: CGPoint(x: rect.minX + 1, y: y - 10))
                path.addLine(to: CGPoint(x: rect.minX - 7, y: y))
                path.addLine(to: CGPoint(x: rect.minX + 1, y: y + 10))
            }
            path.closeSubpath()
        }
        return body.union(tip)
    }
}
