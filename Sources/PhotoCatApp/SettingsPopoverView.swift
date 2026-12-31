import SwiftUI

struct SettingsPopoverView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PCTheme.accentWarm)
                Text("Settings")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(PCTheme.textPrimary)
                Spacer()
                Text(state.colorScheme.displayName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(PCTheme.accentWarm)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(PCTheme.accentWarmSoft))
                    .overlay(Capsule().stroke(PCTheme.accentWarm.opacity(0.32), lineWidth: 0.75))
            }

            PCHairline()

            // Color Scheme picker
            VStack(alignment: .leading, spacing: 7) {
                Text("COLOR SCHEME")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)

                VStack(spacing: 6) {
                    ForEach(PCColorScheme.allCases) { scheme in
                        ColorSchemeCard(
                            scheme: scheme,
                            isSelected: state.colorScheme == scheme
                        ) {
                            PCHaptics.tap()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                state.setColorScheme(scheme)
                            }
                        }
                    }
                }
            }

            PCHairline()

            // Workspace quick toggles
            VStack(alignment: .leading, spacing: 8) {
                Text("WORKSPACE")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)

                SettingsToggleRow(
                    title: "Auto-Advance Culling",
                    subtitle: "Move to next photo on Pick / Reject",
                    isOn: $state.autoAdvanceCulling
                )
                SettingsToggleRow(
                    title: "HDR / EDR Display",
                    subtitle: "Extended dynamic range on supported displays",
                    isOn: $state.hdrDisplayEnabled
                )
                SettingsToggleRow(
                    title: "Show Filmstrip",
                    subtitle: "Display thumbnail strip in Edit view",
                    isOn: $state.showFilmstrip
                )
                SettingsToggleRow(
                    title: "Trackpad Haptics",
                    subtitle: "Tactile feedback on scroll, sliders, and effects",
                    isOn: $state.hapticsEnabled
                )
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(PCTheme.panelBg)
    }
}

private struct ColorSchemeCard: View {
    let scheme: PCColorScheme
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovering = false

    private var preview: PCThemePalette { scheme.palette }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                // Mini macOS workspace preview swatch
                MiniWorkspaceSwatch(palette: preview)

                VStack(alignment: .leading, spacing: 2) {
                    Text(scheme.displayName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                        .lineLimit(1)
                    Text(scheme.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(PCTheme.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                } else {
                    Circle()
                        .strokeBorder(PCTheme.borderStrong, lineWidth: 1.2)
                        .frame(width: 13.5, height: 13.5)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(isSelected ? PCTheme.accentWarmSoft : (isHovering ? PCTheme.elevatedBg : PCTheme.cardBg))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isSelected ? PCTheme.accentWarm : (isHovering ? PCTheme.borderStrong : PCTheme.borderSubtle), lineWidth: isSelected ? 1.2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .pointingHand()
        .onHover { isHovering = $0 }
        .accessibilityLabel("\(scheme.displayName), \(scheme.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct MiniWorkspaceSwatch: View {
    let palette: PCThemePalette

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5)
                .fill(palette.canvasBg)

            HStack(spacing: 2) {
                // Left sidebar strip
                RoundedRectangle(cornerRadius: 2)
                    .fill(palette.panelBg)
                    .frame(width: 9)

                // Center stage mat with tiny accent pill
                ZStack {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(palette.stageBg)
                    Capsule()
                        .fill(palette.accentWarm)
                        .frame(width: 10, height: 3.5)
                }
                .frame(maxWidth: .infinity)

                // Right inspector card strip with status dots
                VStack(spacing: 2.5) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(palette.elevatedBg)
                        .frame(width: 7, height: 3)
                    HStack(spacing: 1.5) {
                        Circle().fill(palette.accentBlue).frame(width: 2.5, height: 2.5)
                        Circle().fill(palette.pickGreen).frame(width: 2.5, height: 2.5)
                        Circle().fill(palette.rejectRed).frame(width: 2.5, height: 2.5)
                    }
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(palette.accentWarm.opacity(0.65))
                        .frame(width: 7, height: 2)
                }
                .padding(.horizontal, 1.5)
                .frame(width: 12)
                .frame(maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 2).fill(palette.cardBg))
            }
            .padding(3)
        }
        .frame(width: 48, height: 32)
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(PCTheme.textPrimary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundColor(PCTheme.textMuted)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(PCTheme.accentWarm)
        }
    }
}
