import AppKit
import SwiftUI

struct WallpaperPresetCard: View {
    static let dismissedKey = "wallpaperPresetCardDismissed"
    @ObservedObject var appStore: AppStore
    let status: WallpaperCaptureStatus
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title
                    Spacer(minLength: 0)
                    headerActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    title
                    headerActions
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            HStack(spacing: 8) {
                tile(style: .glass)
                tile(style: .unfiltered)
            }
            if status == .needsPermission {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "lock")
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(appStore.localized(.wallpaperCaptureRequired))
                        Text(appStore.localized(.wallpaperCaptureHint))
                            .font(.caption)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.36), lineWidth: 0.7)
        }
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(appStore.localized(.wallpaperPresetTitle))
                .font(.headline)
            Text(verbatim: "\(appStore.localized(.backgroundImageSourceDesktopWallpaper)) · \(appStore.localized(.backgroundStyleOptionUnfiltered))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var headerActions: some View {
        HStack(alignment: .center, spacing: 10) {
            action
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(.quaternary, in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(appStore.localized(.wallpaperPresetHide)))
            .help(appStore.localized(.wallpaperPresetHide))
        }
    }

    @ViewBuilder private var action: some View {
        if !appStore.isDesktopWallpaperPresetActive {
            Button(appStore.localized(.wallpaperPresetApply)) { appStore.applyDesktopWallpaperPreset() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
        } else {
            switch status {
            case .checking:
                ProgressView().controlSize(.small)
            case .needsPermission:
                WallpaperSettingsButton(title: appStore.localized(.wallpaperCaptureOpenSettings)).fixedSize()
            case .readable, .authorized:
                Label(appStore.localized(.wallpaperPresetApplied), systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tile(style: AppStore.BackgroundStyle) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        return VStack(spacing: 12) {
            Grid(horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(0..<2) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            Image(nsImage: Self.icons[row * 3 + column])
                                .resizable()
                                .frame(width: 26, height: 26)
                        }
                    }
                }
            }
            Text(appStore.localized(style.localizationKey))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(.black.opacity(0.55), in: Capsule())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 124)
        .background {
            GeometryReader { geometry in
                Image("AboutBackground")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .blur(radius: style == .glass ? 5 : 0, opaque: true)
                    .clipped()
            }
            if style == .glass {
                Color(nsColor: .windowBackgroundColor).opacity(0.2)
                    .liquidGlass(in: shape)
            }
        }
        .clipShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(appStore.localized(style.localizationKey)))
    }

    private static let icons = ["Mail", "Photos", "Maps", "Calculator", "Music", "Notes"].map {
        NSWorkspace.shared.icon(forFile: "/System/Applications/\($0).app")
    }
}
