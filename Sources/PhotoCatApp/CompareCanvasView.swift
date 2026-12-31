import SwiftUI

struct CompareCanvasView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var viewport: CanvasViewport
    @ObservedObject var displayStore: RenderDisplayStore
    @State private var isHoveringCompare = false

    private var compareCursorKind: CanvasCursorKind {
        guard isHoveringCompare else { return .arrow }
        if viewport.activeZoomDirection > 0 { return .zoomIn }
        if viewport.activeZoomDirection < 0 { return .zoomOut }
        return viewport.scale > 1.01 ? .zoomOut : .zoomIn
    }

    var body: some View {
        VStack(spacing: 0) {
            // Compare header bar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                    Text("COMPARE MODE")
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundColor(PCTheme.textPrimary)
                }

                Spacer()

                Button {
                    state.swapComparePhotos()
                } label: {
                    Label("Swap", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(PCTheme.textPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)

                Button {
                    state.showFocusMask.toggle()
                } label: {
                    Label("Focus Mask", systemImage: "scope")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(state.showFocusMask ? .black : PCTheme.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(state.showFocusMask ? Color(red: 0.16, green: 0.90, blue: 0.48) : PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .help("Toggle Focus Mask (⌥F)")

                Text(viewport.formattedZoomLabel)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundColor(!viewport.isFit ? PCTheme.accentWarm : PCTheme.textMuted)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(PCTheme.cardBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                if !viewport.isFit {
                    Button("Fit") { viewport.resetZoom() }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                        .buttonStyle(.plain)
                }

                Button("Done") {
                    state.isCompareMode = false
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(PCTheme.accentForeground)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background(PCTheme.accentWarm)
                .clipShape(Capsule())
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(PCTheme.panelBg)

            PCHairline()

            // Synchronized 50/50 Split Panes
            GeometryReader { geo in
                let paneW = max(1, (geo.size.width - 1) / 2)
                let paneH = max(1, geo.size.height)
                let fitSize = computeFitSize(container: CGSize(width: paneW, height: paneH), aspect: 1.5)

                ZStack {
                    HStack(spacing: 1) {
                        comparePane(
                            badge: "SELECT",
                            badgeColor: PCTheme.accentWarm,
                            photo: state.activePhoto,
                            image: displayStore.hoverPreviewImage ?? displayStore.renderedImage,
                            isLoading: state.isLoadingPhoto,
                            paneSize: CGSize(width: paneW, height: paneH),
                            showStepButtons: false
                        )

                        PCHairline(vertical: true)

                        comparePane(
                            badge: "CANDIDATE",
                            badgeColor: PCTheme.accentBlue,
                            photo: state.compareCandidatePhoto,
                            image: state.compareCandidateImage,
                            isLoading: state.compareCandidateLoading,
                            paneSize: CGSize(width: paneW, height: paneH),
                            showStepButtons: true
                        )
                    }

                    // Shared multitouch monitor: synchronized pinch-zoom & pan; horizontal swipe steps Candidate
                    CanvasMultitouchBridge(
                        isEnabled: state.mode != .catalog && state.isCompareMode,
                        hasImage: displayStore.renderedImage != nil || state.compareCandidateImage != nil,
                        isZoomed: viewport.scale > 1.01,
                        canSwipePhotos: state.photos.count > 1,
                        canNavigatePrev: true,
                        canNavigateNext: true,
                        onZoomBy: { factor, _, fromPinch in
                            viewport.setZoom(viewport.scale * factor, canvasSize: CGSize(width: paneW, height: paneH), fitSize: fitSize, fromPinch: fromPinch)
                        },
                        onSmartZoom: { _ in
                            PCHaptics.alignment()
                            withAnimation(.easeInOut(duration: 0.16)) {
                                viewport.toggleLoupeZoom(canvasSize: CGSize(width: paneW, height: paneH), fitSize: fitSize)
                            }
                        },
                        onPanBy: { dx, dy in
                            viewport.panBy(dx: dx, dy: dy, canvasSize: CGSize(width: paneW, height: paneH), fitSize: fitSize)
                        },
                        onSwipePreview: { _ in },
                        onSwipeNavigate: { delta in
                            state.stepCompareCandidate(delta: delta)
                        },
                        onSwipeCancel: {}
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)
                }
            }
            .background(PCTheme.canvasBg)
            .onHover { hovering in
                isHoveringCompare = hovering
                CanvasCursorManager.set(compareCursorKind)
            }
            .onChange(of: compareCursorKind) { _, next in
                CanvasCursorManager.set(next)
            }
            .onDisappear {
                CanvasCursorManager.clear()
            }
        }
    }

    @ViewBuilder
    private func comparePane(
        badge: String,
        badgeColor: Color,
        photo: PhotoItem?,
        image: CGImage?,
        isLoading: Bool,
        paneSize: CGSize,
        showStepButtons: Bool
    ) -> some View {
        let aspect: CGFloat = {
            guard let cg = image else { return 1.5 }
            return CGFloat(cg.width) / max(1, CGFloat(cg.height))
        }()
        let fit = computeFitSize(container: paneSize, aspect: aspect)

        ZStack {
            PCTheme.canvasBg
                .contentShape(Rectangle())
                .onTapGesture(count: 1, coordinateSpace: .named("ComparePaneSpace")) { location in
                    guard image != nil else { return }
                    PCHaptics.alignment()
                    withAnimation(.easeInOut(duration: 0.16)) {
                        viewport.toggleLoupeZoom(anchor: location, canvasSize: paneSize, fitSize: fit)
                    }
                }

            if let cg = image {
                CALayerImageView(image: cg, nearestMagnification: viewport.scale > 1.25)
                    .frame(width: fit.width, height: fit.height)
                    .scaleEffect(viewport.scale, anchor: .center)
                    .offset(viewport.scale > 1.001 ? viewport.offset : .zero)
                    .onTapGesture(count: 1, coordinateSpace: .named("ComparePaneSpace")) { location in
                        PCHaptics.alignment()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            viewport.toggleLoupeZoom(anchor: location, canvasSize: paneSize, fitSize: fit)
                        }
                    }
            } else if isLoading {
                ProgressView().controlSize(.regular)
            } else {
                Text(showStepButtons ? "No second photo to compare" : "No active photo")
                    .font(.system(size: 12))
                    .foregroundColor(PCTheme.textMuted)
            }

            // Top badge + filename + optional candidate step arrows
            VStack {
                HStack(spacing: 6) {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .foregroundColor(.black)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(badgeColor)
                        .clipShape(RoundedRectangle(cornerRadius: 4))

                    if let photo {
                        Text(photo.filename)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    if showStepButtons {
                        HStack(spacing: 3) {
                            Button { state.stepCompareCandidate(delta: -1) } label: {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 22, height: 22)
                                    .background(PCTheme.panelBg.opacity(0.85))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Previous Candidate (←)")

                            Button { state.stepCompareCandidate(delta: 1) } label: {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 22, height: 22)
                                    .background(PCTheme.panelBg.opacity(0.85))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Next Candidate (→)")
                        }
                    }
                }
                .padding(10)

                Spacer()

                // Bottom per-pane EXIF & quick triage bar
                if let photo {
                    HStack(spacing: 8) {
                        if photo.iso > 0 || photo.aperture > 0 || photo.exposureTime > 0 {
                            Text("\(photo.formattedAperture) · \(photo.formattedShutter) · ISO \(photo.iso)")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(PCTheme.textSecondary)
                        }
                        Spacer()
                        Button {
                            state.setFlag(photo.flag == 1 ? 0 : 1, for: [photo.id])
                        } label: {
                            Image(systemName: photo.flag == 1 ? "flag.fill" : "flag")
                                .font(.system(size: 10.5))
                                .foregroundColor(photo.flag == 1 ? PCTheme.pickGreen : PCTheme.textSecondary)
                        }
                        .accessibilityLabel(photo.flag == 1 ? "Remove pick flag" : "Pick")
                        .help(photo.flag == 1 ? "Remove pick flag" : "Pick")
                        .buttonStyle(.plain)

                        Button {
                            state.setFlag(photo.flag == -1 ? 0 : -1, for: [photo.id])
                        } label: {
                            Image(systemName: photo.flag == -1 ? "xmark.circle.fill" : "xmark.circle")
                                .font(.system(size: 10.5))
                                .foregroundColor(photo.flag == -1 ? PCTheme.rejectRed : PCTheme.textSecondary)
                        }
                        .accessibilityLabel(photo.flag == -1 ? "Remove reject flag" : "Reject")
                        .help(photo.flag == -1 ? "Remove reject flag" : "Reject")
                        .buttonStyle(.plain)

                        HStack(spacing: 1.5) {
                            ForEach(1...5, id: \.self) { star in
                                Button {
                                    state.setRating(photo.rating == star ? 0 : star, for: [photo.id])
                                } label: {
                                    Image(systemName: photo.rating >= star ? "star.fill" : "star")
                                        .font(.system(size: 10))
                                        .foregroundColor(photo.rating >= star ? PCTheme.accentWarm : PCTheme.textMuted)
                                }
                                .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(PCTheme.panelBg.opacity(0.84))
                }
            }
        }
        .coordinateSpace(name: "ComparePaneSpace")
        .frame(width: paneSize.width, height: paneSize.height)
        .clipped()
    }

    private func computeFitSize(container: CGSize, aspect: CGFloat) -> CGSize {
        let pad: CGFloat = 18
        let cw = max(1, container.width - pad * 2)
        let ch = max(1, container.height - pad * 2)
        if cw / ch > aspect {
            return CGSize(width: ch * aspect, height: ch)
        } else {
            return CGSize(width: cw, height: cw / aspect)
        }
    }
}
