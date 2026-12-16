import CoreGraphics

/// AppKit screen coordinates, with the origin at the bottom left.
struct WallpaperGuidePlacement {
    enum Direction { case left, up }
    let origin: CGPoint
    let direction: Direction

    init(window: CGRect?, panelSize: CGSize, visibleFrame: CGRect) {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let rightmost = max(area.minX, area.maxX - panelSize.width)
        let topmost = max(area.minY, area.maxY - panelSize.height)
        guard let window else {
            origin = CGPoint(x: rightmost, y: max(area.minY, area.midY - panelSize.height / 2))
            direction = .left
            return
        }

        if window.maxX + 4 <= rightmost {
            // Align the drag row with the upper part of the permission list.
            let y = window.maxY - window.height * 0.38 - 52
            origin = CGPoint(x: max(area.minX, window.maxX + 4), y: min(topmost, max(area.minY, y)))
            direction = .left
        } else {
            // Stay below the list, or along its lower edge when Settings fills the screen.
            let x = window.maxX - panelSize.width - 12
            let y = window.minY - panelSize.height - 4
            origin = CGPoint(x: min(rightmost, max(area.minX, x)), y: min(topmost, max(area.minY, y)))
            direction = .up
        }
    }
}
