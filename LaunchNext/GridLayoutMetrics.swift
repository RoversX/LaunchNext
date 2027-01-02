import CoreGraphics

/// Computes grid cell geometry and vertical insets for `LaunchpadView.gridRegion`.
/// Outer fullscreen padding is already applied by `launchpadMainContent`.
struct GridLayoutMetrics: Equatable {
    struct Input: Equatable {
        let gridSize: CGSize
        let columns: Int
        let rows: Int
        let columnSpacing: CGFloat
        let rowSpacing: CGFloat
        let iconScale: CGFloat
        let outerTopPadding: CGFloat
        let outerBottomPadding: CGFloat
    }

    let outerTopPadding: CGFloat
    let outerBottomPadding: CGFloat
    let availableWidth: CGFloat
    let availableHeight: CGFloat
    let columnWidth: CGFloat
    let rowHeight: CGFloat
    let iconSize: CGFloat
    let innerTopInset: CGFloat
    let innerBottomInset: CGFloat

    var totalTopPadding: CGFloat { outerTopPadding + innerTopInset }
    var totalBottomPadding: CGFloat { outerBottomPadding + innerBottomInset }

    static func compute(_ input: Input) -> GridLayoutMetrics {
        let safeColumns = max(1, input.columns)
        let safeRows = max(1, input.rows)
        // Outer fullscreen padding is already applied by `launchpadMainContent`.
        // Inner grid insets stay zero so neither the CA grid nor the SwiftUI grid
        // subtracts or pads top/bottom a second time.
        let innerTopInset: CGFloat = 0
        let innerBottomInset: CGFloat = 0
        let availableWidth = max(0, input.gridSize.width)
        let availableHeight = max(0, input.gridSize.height)

        let totalRowSpacing = input.rowSpacing * CGFloat(max(safeRows - 1, 0))
        let rowHeight = max(56, (availableHeight - totalRowSpacing) / CGFloat(safeRows))

        let totalColumnSpacing = input.columnSpacing * CGFloat(max(safeColumns - 1, 0))
        let columnWidth = max(40, (availableWidth - totalColumnSpacing) / CGFloat(safeColumns))

        let clampedScale = min(max(input.iconScale, 0.6), 1.15)
        let iconSize = min(columnWidth, rowHeight) * clampedScale

        return GridLayoutMetrics(outerTopPadding: input.outerTopPadding,
                                 outerBottomPadding: input.outerBottomPadding,
                                 availableWidth: availableWidth,
                                 availableHeight: availableHeight,
                                 columnWidth: columnWidth,
                                 rowHeight: rowHeight,
                                 iconSize: iconSize,
                                 innerTopInset: innerTopInset,
                                 innerBottomInset: innerBottomInset)
    }
}
