// Flight curves and snapshot blending adapted from AskForPermission (MIT, Copyright (c) 2026 Riko).
// https://github.com/riko2chen/AskForPermission/tree/91f4dde33f9f5dd58a89d72f3f05aa4b149a1f0e
// See AskForPermission-LICENSE.txt.
import AppKit
import QuartzCore

struct WallpaperGuideSource {
    let frame: CGRect
    let image: NSImage?

    init?(button: NSButton) {
        guard let window = button.window else { return nil }
        frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        image = Self.snapshot(of: button)
    }

    static func snapshot(of view: NSView) -> NSImage? {
        view.layoutSubtreeIfNeeded()
        guard !view.bounds.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }
}

/// Only the visual handoff uses this window. The real permission card owns all input.
final class WallpaperGuideFlight: NSPanel {
    private let sourceLayer = CALayer()
    private let targetLayer = CALayer()

    init(source: WallpaperGuideSource) {
        super.init(contentRect: source.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        let host = NSView(frame: CGRect(origin: .zero, size: source.frame.size))
        host.wantsLayer = true
        for layer in [sourceLayer, targetLayer] {
            layer.contentsGravity = .resize
            layer.minificationFilter = .trilinear
            host.layer?.addSublayer(layer)
        }
        contentView = host
        sourceLayer.contents = source.image
        draw(from: source.frame, to: source.frame, progress: 0)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func fly(from source: CGRect, to destination: CGRect, image: NSImage) async {
        targetLayer.contents = image
        let start = CACurrentMediaTime()
        while !Task.isCancelled {
            let progress = min(1, (CACurrentMediaTime() - start) / 0.78)
            draw(from: source, to: destination, progress: progress)
            if progress == 1 { return }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        }
    }

    private func draw(from a: CGRect, to b: CGRect, progress t: CGFloat) {
        let u = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        let width = a.width + (b.width - a.width) * u
        let height = a.height + (b.height - a.height) * u
        let x = a.midX + (b.midX - a.midX) * u
        let apex = max(a.midY, b.midY) + 160
        let y = (1 - u) * (1 - u) * a.midY + 2 * (1 - u) * u * apex + u * u * b.midY
        let blend = min(1, max(0, (t - 0.35) / 0.30))
        let opacity = Float(blend * blend * (3 - 2 * blend))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrame(CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), display: false)
        sourceLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        targetLayer.frame = sourceLayer.frame
        sourceLayer.opacity = 1 - opacity
        targetLayer.opacity = opacity
        CATransaction.commit()
    }
}
