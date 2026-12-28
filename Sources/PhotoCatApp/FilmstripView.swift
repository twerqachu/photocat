import SwiftUI

struct FilmstripView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            // Compact 2×2 triage filter grid (All / Picks / 3★+ / New)
            VStack(spacing: 4) {
                HStack(spacing: 4) {
                    filterPill(.all)
                    filterPill(.picks)
                }
                HStack(spacing: 4) {
                    filterPill(.rated)
                    filterPill(.unflagged)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 8)

            PCHairline(vertical: true)
                .frame(height: 52)

            // Quick prev button
            Button { state.navigatePhoto(delta: -1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 22, height: 64)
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
                        .frame(height: 64)
                    } else {
                        LazyHStack(spacing: 8) {
                            ForEach(items) { photo in
                                FilmstripThumb(
                                    photo: photo,
                                    isActive: state.activePhotoID == photo.id,
                                    isSelected: state.selectedPhotoIDs.contains(photo.id),
                                    thumbRevision: state.thumbnailRevision
                                )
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
            Button { state.navigatePhoto(delta: 1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(PCTheme.textMuted)
                    .frame(width: 22, height: 64)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHand()
            .help("Next Photo (→)")
        }
        .frame(height: 82)
        .background(PCTheme.panelBg)
    }

    private func filterPill(_ f: FilmstripFilter) -> some View {
        let active = state.filmstripFilter == f
        return Button {
            withAnimation(.easeInOut(duration: 0.12)) {
                state.filmstripFilter = f
            }
        } label: {
            Text(f.rawValue)
                .font(.system(size: 9, weight: active ? .bold : .medium))
                .foregroundColor(active ? .black : PCTheme.textSecondary)
                .frame(width: 38, height: 21)
                .background(
                    RoundedRectangle(cornerRadius: 4.5)
                        .fill(active ? PCTheme.accentWarm : Color.white.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .pointingHand()
    }
}

private struct FilmstripThumb: View {
    let photo: PhotoItem
    let isActive: Bool
    var isSelected: Bool = false
    let thumbRevision: Int
    @State private var thumb: NSImage?
    @State private var isHovering = false

    private let slideHeight: CGFloat = 62

    private var slideWidth: CGFloat {
        let aspect: CGFloat
        if let img = thumb, img.size.height > 0, img.size.width > 0 {
            aspect = img.size.width / img.size.height
        } else if photo.height > 0 && photo.width > 0 {
            aspect = CGFloat(photo.width) / CGFloat(photo.height)
        } else {
            aspect = 1.5
        }
        return min(max(slideHeight * aspect, 40.0), 94.0)
    }

    var body: some View {
        let w = slideWidth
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
                    if photo.isRaw {
                        Text("RAW")
                            .font(.system(size: 7.5, weight: .bold))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundColor(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(PCTheme.accentWarm.opacity(0.92))
                            .clipShape(RoundedRectangle(cornerRadius: 2.5))
                    }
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
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isActive ? PCTheme.accentWarm : (isSelected ? PCTheme.accentBlue : (isHovering ? Color.white.opacity(0.32) : PCTheme.borderSubtle)),
                        lineWidth: isActive || isSelected ? 2 : 1)
        )
        .shadow(color: isActive ? PCTheme.accentWarm.opacity(0.35) : .clear, radius: 5)
        .scaleEffect(isHovering && !isActive ? 1.03 : 1.0)
        .opacity(photo.flag == -1 ? 0.42 : (isActive ? 1.0 : (isHovering ? 0.94 : 0.76)))
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(photo.filename)
        .task(id: "\(photo.thumbPath)#\(thumbRevision)") {
            let p = photo.thumbPath
            guard !p.isEmpty else { return }
            if let cached = ThumbnailCache.shared.image(forPath: p) {
                thumb = cached
                return
            }
            if let ns = await Task.detached(priority: .utility, operation: {
                NSImage(contentsOfFile: p)
            }).value {
                ThumbnailCache.shared.store(ns, forPath: p)
                thumb = ns
            }
        }
        .onHover { isHovering = $0 }
    }
}
