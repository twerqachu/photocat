import SwiftUI

struct FilmstripView: View {
    @EnvironmentObject var state: AppState
    var height: CGFloat = 86

    var body: some View {
        let slideHeight = max(44, height - 20)
        HStack(spacing: 0) {
            // Quick prev button
            Button {
                PCHaptics.alignment()
                state.navigatePhoto(delta: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Previous Photo (←)")

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    let items = state.filmstripPhotos
                    if items.isEmpty {
                        HStack {
                            Text("No photos match '\(state.filmstripFilter.rawValue)'")
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textMuted)
                                .padding(.horizontal, 12)
                        }
                        .frame(height: slideHeight)
                    } else {
                        LazyHStack(spacing: 8) {
                            ForEach(items) { photo in
                                FilmstripThumb(
                                    photo: photo,
                                    isActive: state.activePhotoID == photo.id,
                                    isSelected: state.selectedPhotoIDs.contains(photo.id),
                                    thumbRevision: state.thumbnailRevision,
                                    slideHeight: slideHeight
                                )
                                .equatable()
                                .id(photo.id)
                                .onTapGesture {
                                    let mods = NSEvent.modifierFlags
                                    state.selectPhoto(
                                        photo,
                                        extendSelection: mods.contains(.command),
                                        rangeSelection: mods.contains(.shift),
                                        orderedList: items
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 8)
                    }
                }
                .onChange(of: state.activePhotoID) { _, newID in
                    if let id = newID {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }

            // Quick next button
            Button {
                PCHaptics.alignment()
                state.navigatePhoto(delta: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Next Photo (→)")
        }
        .padding(.horizontal, 4)
        .frame(height: height)
        .background(PCTheme.panelBg)
    }
}

/// Floating glass filter pill positioned left of CanvasTriageHUD above the full-width filmstrip.
struct FilmstripFilterHUD: View {
    @Binding var selection: FilmstripFilter

    var body: some View {
        HStack(spacing: 2) {
            ForEach(FilmstripFilter.allCases) { f in
                let active = selection == f
                Button {
                    PCHaptics.tap()
                    withAnimation(.easeInOut(duration: 0.12)) {
                        selection = f
                    }
                } label: {
                    Text(f.rawValue)
                        .font(.system(size: 10, weight: active ? .bold : .semibold))
                        .foregroundColor(active ? PCTheme.accentForeground : PCTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Capsule().fill(active ? PCTheme.accentWarm : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .pointingHand()
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(Capsule().fill(.ultraThinMaterial))
        .background(Capsule().fill(PCTheme.glassTint))
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }
}

private struct FilmstripThumb: View, Equatable {
    static func == (lhs: FilmstripThumb, rhs: FilmstripThumb) -> Bool {
        lhs.photo == rhs.photo
            && lhs.isActive == rhs.isActive
            && lhs.isSelected == rhs.isSelected
            && lhs.thumbRevision == rhs.thumbRevision
            && lhs.slideHeight == rhs.slideHeight
    }

    let photo: PhotoItem
    let isActive: Bool
    var isSelected: Bool = false
    let thumbRevision: Int
    let slideHeight: CGFloat
    @State private var thumb: NSImage?
    @State private var isHovering = false

    init(
        photo: PhotoItem,
        isActive: Bool,
        isSelected: Bool = false,
        thumbRevision: Int,
        slideHeight: CGFloat
    ) {
        self.photo = photo
        self.isActive = isActive
        self.isSelected = isSelected
        self.thumbRevision = thumbRevision
        self.slideHeight = slideHeight
        _thumb = State(initialValue: ThumbnailCache.shared.cached(for: photo))
    }

    private var slideWidth: CGFloat {
        let aspect: CGFloat
        if let img = thumb, img.size.height > 0, img.size.width > 0 {
            aspect = img.size.width / img.size.height
        } else if photo.height > 0 && photo.width > 0 {
            aspect = CGFloat(photo.width) / CGFloat(photo.height)
        } else {
            aspect = 1.5
        }
        return min(max(slideHeight * aspect, slideHeight * 0.65), slideHeight * 1.65)
    }

    var body: some View {
        let w = slideWidth
        let cornerR = min(8, max(5, slideHeight * 0.08))
        ZStack {
            Rectangle()
                .fill(PCTheme.stageBg)
                .frame(width: w, height: slideHeight)

            if let img = thumb {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: w, height: slideHeight)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 14))
                    .foregroundColor(PCTheme.textMuted)
            }

            VStack {
                HStack {
                    Spacer()
                    if photo.flag == 1 {
                        Image(systemName: "flag.fill")
                            .font(.system(size: 8))
                            .foregroundColor(PCTheme.pickGreen)
                    } else if photo.flag == -1 {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(PCTheme.rejectRed)
                    }
                }
                Spacer()
                HStack(spacing: 3) {
                    Spacer()
                    if photo.isEdited {
                        Circle()
                            .fill(PCTheme.accentBlue)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 0.5))
                    }
                    if photo.isFavorite {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(.pink)
                            .shadow(color: .black.opacity(0.7), radius: 1.5)
                    }
                }
            }
            .padding(4)
        }
        .frame(width: w, height: slideHeight)
        .clipShape(RoundedRectangle(cornerRadius: cornerR))
        .overlay(
            RoundedRectangle(cornerRadius: cornerR)
                .strokeBorder(isActive ? PCTheme.accentWarm : (isSelected ? PCTheme.accentBlue : (isHovering ? Color.white.opacity(0.32) : PCTheme.borderSubtle)),
                        lineWidth: isActive || isSelected ? 2 : 1)
        )
        .shadow(color: isActive ? PCTheme.accentWarm.opacity(0.35) : .clear, radius: 5)
        .opacity(photo.flag == -1 ? 0.42 : (isActive ? 1.0 : (isHovering ? 0.94 : 0.76)))
        .help(photo.filename)
        .task(id: "\(photo.thumbPath)#\(thumbRevision)#\(photo.isEdited)") {
            if let hit = ThumbnailCache.shared.cached(for: photo) {
                if thumb !== hit { thumb = hit }
                return
            }
            if let ns = await ThumbnailCache.shared.load(for: photo) { thumb = ns }
        }
        .onHover { isHovering = $0 }
    }
}
