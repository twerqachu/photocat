import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CatalogView: View {
    @EnvironmentObject var state: AppState
    @State private var showNewAlbumPopover = false
    @State private var newAlbumName = ""
    @State private var isDropTargeted = false
    @State private var lastClickPhotoID: Int64?
    @State private var lastClickTime: TimeInterval = 0

    var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar
            if state.showSidebar {
                CatalogSidebarView(showNewAlbumPopover: $showNewAlbumPopover, newAlbumName: $newAlbumName)
                    .frame(width: 224)
                    .transition(.move(edge: .leading))

                PCHairline(vertical: true)
            }

            // Center Photo Grid
            VStack(spacing: 0) {
                CatalogFilterBar()
                    .zIndex(10)
                PCHairline()

                ZStack(alignment: .bottom) {
                    if state.photos.isEmpty {
                        emptyStateView
                    } else {
                        CatalogPhotoGridView(
                            gridLayout: state.catalogGrid,
                            lastClickPhotoID: $lastClickPhotoID,
                            lastClickTime: $lastClickTime,
                            contextMenuBuilder: { photo in AnyView(photoContextMenu(for: photo)) }
                        )
                    }

                    // Floating Multi-Selection Batch Bar
                    if state.selectedPhotoIDs.count > 1 {
                        let targets = state.selectedPhotoIDs
                        HStack(spacing: 10) {
                            Text("\(targets.count) selected")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)

                            if targets.count < state.photos.count {
                                Button("All") {
                                    state.selectAllPhotos()
                                }
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(PCTheme.accentBlue)
                                .buttonStyle(.plain)
                                .pointingHand()
                                .help("Select All (⌘A)")
                            }

                            PCHairline(vertical: true).frame(height: 16)

                            Button { state.setFlag(1, for: targets) } label: {
                                Label("Pick", systemImage: "flag.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.pickGreen)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            Button { state.setFlag(-1, for: targets) } label: {
                                Label("Reject", systemImage: "xmark.circle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.rejectRed)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            Button {
                                state.openSyncSheet()
                            } label: {
                                Label("Sync Edits", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(PCTheme.accentWarm)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            Menu {
                                Button {
                                    state.clearEdits(for: targets)
                                } label: {
                                    Label("Clear Edits", systemImage: "slider.horizontal.3")
                                }
                                Button {
                                    state.clearLocation(for: targets)
                                } label: {
                                    Label("Clear Location", systemImage: "location.slash")
                                }
                                Button {
                                    state.clearAITags(for: targets)
                                } label: {
                                    Label("Clear AI Tags", systemImage: "wand.and.stars.inverse")
                                }
                                Button {
                                    state.setRating(0, for: targets)
                                } label: {
                                    Label("Clear Rating", systemImage: "star.slash")
                                }
                                Button {
                                    state.setFlag(0, for: targets)
                                } label: {
                                    Label("Clear Flag", systemImage: "flag.slash")
                                }
                                Button {
                                    state.setFavorite(false, for: targets)
                                } label: {
                                    Label("Remove Favorite", systemImage: "heart.slash")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    state.clearAllAttributes(for: targets)
                                } label: {
                                    Label("Clear All (Edits & Tags)", systemImage: "eraser.fill")
                                }
                            } label: {
                                Label("Clear", systemImage: "eraser")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.textPrimary)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()

                            Button {
                                let arr = state.photos.filter { targets.contains($0.id) }
                                if arr.count >= 2 {
                                    state.selectPhoto(arr[0], openIn: .edit)
                                    state.compareCandidateID = arr[1].id
                                    if !state.isCompareMode {
                                        state.toggleCompareMode()
                                    }
                                }
                            } label: {
                                Label("Compare", systemImage: "rectangle.split.2x1")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.textPrimary)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            Button {
                                state.showExportSheet = true
                            } label: {
                                Label("Export", systemImage: "square.and.arrow.up")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(PCTheme.accentBlue)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()

                            PCHairline(vertical: true).frame(height: 16)

                            Button("Deselect") {
                                state.deselectAllPhotos()
                            }
                            .font(.system(size: 11))
                            .foregroundColor(PCTheme.textSecondary)
                            .buttonStyle(.plain)
                            .pointingHand()
                            .help("Deselect All (⌘D)")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(PCTheme.panelBg.opacity(0.94))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(PCTheme.borderStrong, lineWidth: 1))
                        .shadow(color: .black.opacity(0.55), radius: 12, y: 4)
                        .padding(.bottom, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(PCTheme.accentWarm, style: StrokeStyle(lineWidth: 2.5, dash: [8]))
                            .background(PCTheme.accentWarm.opacity(0.08))
                            .padding(12)
                            .overlay(
                                VStack(spacing: 8) {
                                    Image(systemName: "arrow.down.doc.fill")
                                        .font(.system(size: 36))
                                        .foregroundColor(PCTheme.accentWarm)
                                    Text("Drop Photos or Folders to Import")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundColor(.white)
                                }
                            )
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PCTheme.canvasBg)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    state.handleDrop(providers: providers)
                }
            }

            if state.showInspector {
                PCHairline(vertical: true)
                CatalogInspectorView()
                    .frame(width: 274)
            }
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(PCTheme.cardBg)
                    .frame(width: 78, height: 78)
                Image(systemName: "photo.stack")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(PCTheme.accentWarm)
            }

            Text(state.activeView == .all ? "No Photos" : "No Matching Photos")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(PCTheme.textPrimary)

            if state.activeView == .all {
                HStack(spacing: 10) {
                    Button {
                        state.openImportPhotosDialog()
                    } label: {
                        Label("Import Photos", systemImage: "photo.badge.plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(PCTheme.accentWarm)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()

                    Button {
                        state.openImportFolderDialog()
                    } label: {
                        Label("Import Folder", systemImage: "folder.badge.plus")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(PCTheme.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(PCTheme.elevatedBg)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()

                    Button {
                        state.loadDemoPhotos()
                    } label: {
                        Label("Load Demo Photos", systemImage: "sparkles")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(PCTheme.accentBlue)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(PCTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.accentBlue.opacity(0.4), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                }
                .padding(.top, 4)
            }
        }
        .padding(32)
    }

    @ViewBuilder
    private func photoContextMenu(for photo: PhotoItem) -> some View {
        let targets: Set<Int64> = state.selectedPhotoIDs.contains(photo.id) ? state.selectedPhotoIDs : [photo.id]

        Button("Open in Edit") { state.selectPhoto(photo, openIn: .edit) }
        Divider()
        Button("Copy Adjustments") {
            state.selectPhoto(photo)
            state.copyAdjustments()
        }
        Button("Paste Adjustments") {
            state.pasteAdjustments(toSelectedInCatalog: true)
        }
        .disabled(state.clipboardParams == nil)

        Menu("Apply Preset") {
            ForEach(state.presets) { preset in
                Button(preset.name) {
                    state.applyPresetToPhotos(preset, photoIDs: targets)
                }
            }
        }

        if !state.albums.isEmpty {
            Menu("Add to Album") {
                ForEach(state.albums) { album in
                    Button(album.name) {
                        state.addPhotos(targets, toAlbum: album.id)
                    }
                }
            }
        }
        Divider()
        Button(photo.isFavorite ? "Remove Favorite" : "Add to Favorites") {
            state.toggleFavorite(for: photo.id)
        }
        Menu("Set Rating") {
            ForEach(0...5, id: \.self) { r in
                Button(r == 0 ? "No Rating" : String(repeating: "★", count: r)) {
                    state.setRating(r, for: targets)
                }
            }
        }
        Menu("Set Flag") {
            Button("Pick") { state.setFlag(1, for: targets) }
            Button("Reject") { state.setFlag(-1, for: targets) }
            Button("Unflagged") { state.setFlag(0, for: targets) }
        }
        Menu(targets.count > 1 ? "Clear (\(targets.count) Photos)" : "Clear") {
            Button {
                state.clearEdits(for: targets)
            } label: {
                Label("Clear Edits", systemImage: "slider.horizontal.3")
            }
            Button {
                state.clearLocation(for: targets)
            } label: {
                Label("Clear Location", systemImage: "location.slash")
            }
            Button {
                state.clearAITags(for: targets)
            } label: {
                Label("Clear AI Tags", systemImage: "wand.and.stars.inverse")
            }
            Button {
                state.setRating(0, for: targets)
            } label: {
                Label("Clear Rating", systemImage: "star.slash")
            }
            Button {
                state.setFlag(0, for: targets)
            } label: {
                Label("Clear Flag", systemImage: "flag.slash")
            }
            Button {
                state.setFavorite(false, for: targets)
            } label: {
                Label("Remove Favorite", systemImage: "heart.slash")
            }
            Divider()
            Button(role: .destructive) {
                state.clearAllAttributes(for: targets)
            } label: {
                Label("Clear All (Edits & Tags)", systemImage: "eraser.fill")
            }
        }
        Divider()
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: photo.path)])
        }
        Button("Remove from Catalog", role: .destructive) {
            state.removePhotos(targets)
        }
    }
}

private struct CatalogSidebarView: View {
    @EnvironmentObject var state: AppState
    @Binding var showNewAlbumPopover: Bool
    @Binding var newAlbumName: String
    @State private var isHoveringAdd = false

    var body: some View {
        VStack(spacing: 0) {
            Menu {
                Button {
                    state.openImportPhotosDialog()
                } label: {
                    Label("Import Photos / RAW...", systemImage: "photo.on.rectangle.angled")
                }
                Button {
                    state.openImportFolderDialog()
                } label: {
                    Label("Import Folder...", systemImage: "folder.badge.plus")
                }
                Divider()
                Button {
                    state.loadDemoPhotos()
                } label: {
                    Label("Load Demo Photos", systemImage: "sparkles")
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                    Text("Add Photos")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(PCTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6.5)
                .background(isHoveringAdd ? Color.white.opacity(0.14) : PCTheme.elevatedBg)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .pointingHand()
            .onHover { isHoveringAdd = $0 }
            .shortcutHint("⌘I", alignment: .bottom, x: 0, y: 9)
            .padding(10)
            .zIndex(10)

            PCHairline()

            ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Library smart views
                VStack(alignment: .leading, spacing: 2) {
                    sectionHeader("LIBRARY")
                    sidebarRow(icon: "photo.on.rectangle", title: "All Photos", count: state.counts.all, view: .all)
                    sidebarRow(icon: "clock", title: "Recently Added", count: state.counts.recent, view: .recent)
                    sidebarRow(icon: "heart", title: "Favorites", count: state.counts.favorites, view: .favorites)
                    sidebarRow(icon: "camera.filters", title: "RAW Photos", count: state.counts.raw, view: .raw)
                    sidebarRow(icon: "slider.horizontal.3", title: "Edited", count: state.counts.edited, view: .edited)
                    sidebarRow(icon: "flag.fill", title: "Picks", count: state.counts.picks, view: .picks)
                    sidebarRow(icon: "xmark.circle", title: "Rejected", count: state.counts.rejected, view: .rejected)
                }

                // Folders
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        sectionHeader("FOLDERS")
                        Spacer()
                        Button {
                            state.openImportFolderDialog()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .padding(.trailing, 8)
                    }
                    if state.folders.isEmpty {
                        Text("No folders yet")
                            .font(.system(size: 11))
                            .foregroundColor(PCTheme.textMuted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 3)
                    } else {
                        ForEach(state.folders) { folder in
                            sidebarRow(icon: "folder", title: folder.name, count: folder.count, view: .folder(folder.path))
                        }
                    }
                }

                // AI Smart Auto-Cataloging (Apple Vision ANE)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        sectionHeader("AI SMART")
                        Spacer()
                        Button {
                            state.showAICatalogSheet = true
                        } label: {
                            Image(systemName: "wand.and.sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(state.isOrganizingAI ? PCTheme.accentWarm : PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .padding(.trailing, 8)
                        .help("AI Auto-Catalog by Criteria...")
                    }
                    if state.aiSummary.analyzed == 0 {
                        Button {
                            state.showAICatalogSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10))
                                    .foregroundColor(PCTheme.accentWarm)
                                Text("Auto-Catalog by AI...")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PCTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                    } else {
                        if state.aiSummary.best > 0 {
                            sidebarRow(
                                icon: "star.circle.fill",
                                title: "Best Shots",
                                count: state.aiSummary.best,
                                view: .aiQuality("Best", "Best Shots")
                            )
                        }
                        if state.aiSummary.duplicates > 0 {
                            sidebarRow(
                                icon: "square.stack.3d.down.right",
                                title: "Burst Duplicates",
                                count: state.aiSummary.duplicates,
                                view: .aiQuality("Duplicates", "Burst Duplicates")
                            )
                        }
                        if state.aiSummary.blurry > 0 {
                            sidebarRow(
                                icon: "aqi.medium",
                                title: "Blurry / Soft",
                                count: state.aiSummary.blurry,
                                view: .aiQuality("Blurry", "Blurry / Soft")
                            )
                        }
                        if state.aiSummary.blinked > 0 {
                            sidebarRow(
                                icon: "eye.slash",
                                title: "Closed Eyes",
                                count: state.aiSummary.blinked,
                                view: .aiQuality("Blinked", "Closed Eyes")
                            )
                        }
                        ForEach(state.aiCategories) { cat in
                            sidebarRow(
                                icon: cat.icon,
                                title: cat.label,
                                count: cat.count,
                                view: .aiCategory(cat.label)
                            )
                        }
                    }
                }

                // Locations (EXIF GPS + GeoCLIP ONNX)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        sectionHeader("LOCATIONS")
                        Spacer()
                        Button {
                            state.showMapSheet = true
                        } label: {
                            Image(systemName: "map")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Open Locations Map")

                        Button {
                            state.organizePhotosByLocation()
                        } label: {
                            Image(systemName: "location.magnifyingglass")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(state.isOrganizingGeo ? PCTheme.accentWarm : PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand(!state.isOrganizingGeo)
                        .disabled(state.isOrganizingGeo)
                        .padding(.trailing, 8)
                        .help("Organize photos by EXIF GPS + GeoCLIP AI")
                    }
                    if state.locations.isEmpty {
                        Button {
                            state.organizePhotosByLocation()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10))
                                    .foregroundColor(PCTheme.accentWarm)
                                Text("Detect & Group Places")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(PCTheme.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PCTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                    } else {
                        ForEach(state.locations) { loc in
                            sidebarRow(
                                icon: loc.aiCount > 0 ? "mappin.and.ellipse" : "location.fill",
                                title: loc.label,
                                count: loc.count,
                                view: .location(loc.label)
                            )
                            .contextMenu {
                                Button("Fix / Teach Location...") {
                                    state.openGeoCorrection(locationLabel: loc.label)
                                }
                                Button("Open on Map...") {
                                    state.showMapSheet = true
                                }
                            }
                        }
                    }
                }

                // Smart Trips (Location + contiguous dates)
                if !state.trips.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        sectionHeader("TRIPS")
                        ForEach(state.trips) { trip in
                            sidebarRow(
                                icon: "suitcase",
                                title: trip.title,
                                count: trip.count,
                                view: .trip(
                                    location: trip.locationLabel,
                                    startDate: trip.startDate,
                                    endDate: trip.endDate,
                                    title: trip.title
                                )
                            )
                        }
                    }
                }

                // Albums
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        sectionHeader("ALBUMS")
                        Spacer()
                        Button {
                            newAlbumName = ""
                            showNewAlbumPopover = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .padding(.trailing, 8)
                        .popover(isPresented: $showNewAlbumPopover, arrowEdge: .trailing) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("New Album")
                                    .font(.system(size: 13, weight: .semibold))
                                TextField("Album name", text: $newAlbumName)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 200)
                                    .onSubmit {
                                        state.createAlbum(name: newAlbumName)
                                        showNewAlbumPopover = false
                                    }
                                HStack {
                                    Spacer()
                                    Button("Cancel") { showNewAlbumPopover = false }
                                    Button("Create") {
                                        state.createAlbum(name: newAlbumName)
                                        showNewAlbumPopover = false
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .padding(14)
                        }
                    }
                    if state.albums.isEmpty {
                        Text("No albums yet")
                            .font(.system(size: 11))
                            .foregroundColor(PCTheme.textMuted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 3)
                    } else {
                        ForEach(state.albums) { album in
                            sidebarRow(icon: "rectangle.stack", title: album.name, count: album.count, view: .album(album.id, album.name))
                                .contextMenu {
                                    Button("Delete Album", role: .destructive) {
                                        state.deleteAlbum(album)
                                    }
                                }
                        }
                    }
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 6)
            }
        }
        .background(PCTheme.panelBg)
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .tracking(0.8)
            .foregroundColor(PCTheme.textMuted)
            .padding(.horizontal, 10)
            .padding(.bottom, 3)
    }

    private func sidebarRow(icon: String, title: String, count: Int, view: LibraryView) -> some View {
        SidebarRowView(
            icon: icon,
            title: title,
            count: count,
            isActive: state.activeView == view
        ) {
            state.selectView(view)
        }
    }
}

private struct SidebarRowView: View {
    let icon: String
    let title: String
    let count: Int
    let isActive: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Capsule()
                    .fill(isActive ? PCTheme.accentWarm : Color.clear)
                    .frame(width: 2.5, height: 14)
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundColor(isActive ? PCTheme.accentWarm : (isHovering ? PCTheme.textPrimary : PCTheme.textSecondary))
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                    .foregroundColor(isActive ? PCTheme.textPrimary : (isHovering ? PCTheme.textPrimary : PCTheme.textSecondary))
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(isActive ? PCTheme.textPrimary : PCTheme.textMuted)
            }
            .padding(.leading, 4)
            .padding(.trailing, 10)
            .padding(.vertical, 5.5)
            .background(isActive ? PCTheme.elevatedBg : (isHovering ? PCTheme.hoverBg : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHand()
        .onHover { isHovering = $0 }
    }
}

private struct CatalogPhotoGridView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var gridLayout: CatalogGridLayout
    @Binding var lastClickPhotoID: Int64?
    @Binding var lastClickTime: TimeInterval
    let contextMenuBuilder: (PhotoItem) -> AnyView

    var body: some View {
        ScrollView {
            let size = gridLayout.cardSize
            let columns = [GridItem(.adaptive(minimum: size, maximum: size + 60), spacing: 14)]
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(state.photos) { photo in
                    CatalogPhotoCard(
                        photo: photo,
                        isSelected: state.selectedPhotoIDs.contains(photo.id),
                        isActive: state.activePhotoID == photo.id,
                        cardSize: size,
                        originalAspect: state.catalogOriginalAspect,
                        thumbRevision: state.thumbnailRevision,
                        showSelectionCheck: state.selectedPhotoIDs.count > 1,
                        showBurstBadge: {
                            if case .aiQuality(let key, _) = state.activeView { return key == "Duplicates" }
                            return false
                        }(),
                        onToggleSelect: { state.togglePhotoSelection(photo) },
                        onToggleFav: { state.toggleFavorite(for: photo.id) },
                        onTogglePick: { state.setFlag(photo.flag == 1 ? 0 : 1, for: [photo.id]) },
                        onToggleReject: { state.setFlag(photo.flag == -1 ? 0 : -1, for: [photo.id]) }
                    )
                    .equatable()
                    .contentShape(Rectangle())
                    .pointingHand()
                    .onTapGesture {
                        let mods = NSEvent.modifierFlags
                        let extend = mods.contains(.command)
                        let range = mods.contains(.shift)
                        let now = ProcessInfo.processInfo.systemUptime
                        let clickCount = NSApp?.currentEvent?.clickCount ?? 1
                        let isDoubleClick = !extend && !range
                            && lastClickPhotoID == photo.id
                            && (clickCount >= 2 || (now - lastClickTime) <= NSEvent.doubleClickInterval)
                        if isDoubleClick {
                            lastClickPhotoID = nil
                            lastClickTime = 0
                            state.selectPhoto(photo, openIn: .edit)
                        } else {
                            lastClickPhotoID = photo.id
                            lastClickTime = now
                            state.selectPhoto(
                                photo,
                                extendSelection: extend,
                                rangeSelection: range,
                                orderedList: state.photos
                            )
                        }
                    }
                    .contextMenu {
                        contextMenuBuilder(photo)
                    }
                }
            }
            .padding(16)
            .padding(.bottom, state.selectedPhotoIDs.count > 1 ? 56 : 0)
        }
    }
}

private struct CatalogFilterBar: View {
    @EnvironmentObject var state: AppState
    @State private var showFilterPopover = false

    private var activeFilterCount: Int {
        var c = 0
        if !state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { c += 1 }
        if state.rawOnly { c += 1 }
        if state.editedOnly { c += 1 }
        if state.minRating > 0 { c += 1 }
        if state.flagFilter >= -1 && state.flagFilter <= 1 { c += 1 }
        return c
    }

    private func clearAllFilters() {
        state.searchText = ""
        state.rawOnly = false
        state.editedOnly = false
        state.minRating = 0
        state.flagFilter = -2
        Task { await state.refreshCatalog() }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(state.activeView.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(PCTheme.textPrimary)
                .lineLimit(1)

            Text("\(state.photos.count)")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(PCTheme.textMuted)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(minWidth: 26)
                .background(PCTheme.cardBg)
                .clipShape(Capsule())

            let allSelected = !state.photos.isEmpty && state.selectedPhotoIDs.count >= state.photos.count
            PCIconButton(
                icon: allSelected ? "checkmark.square.fill" : "checkmark.square",
                isActive: allSelected,
                activeColor: PCTheme.accentBlue,
                isDisabled: state.photos.isEmpty,
                helpText: allSelected ? "Deselect All (⌘D)" : "Select All (⌘A)"
            ) {
                if allSelected {
                    state.deselectAllPhotos()
                } else {
                    state.selectAllPhotos()
                }
            }
            .shortcutHint("⌘A", alignment: .bottom, x: 0, y: 9)

            Spacer()

            // Consolidated Filter popover (Search, RAW, Edited, Rating, Flag)
            Button {
                showFilterPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: activeFilterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5))
                    Text("Filter")
                        .font(.system(size: 11, weight: .medium))
                    if activeFilterCount > 0 {
                        Text("\(activeFilterCount)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundColor(.black)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(PCTheme.accentWarm)
                            .clipShape(Capsule())
                    }
                }
                .foregroundColor(activeFilterCount > 0 ? PCTheme.accentWarm : PCTheme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(activeFilterCount > 0 ? PCTheme.accentWarmSoft : PCTheme.cardBg)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(activeFilterCount > 0 ? PCTheme.accentWarm.opacity(0.4) : PCTheme.borderSubtle, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .pointingHand()
            .fixedSize()
            .help("Filter & Search Photos")
            .popover(isPresented: $showFilterPopover, arrowEdge: .bottom) {
                filterPopoverContent
            }

            if activeFilterCount > 0 {
                PCIconButton(
                    icon: "xmark",
                    helpText: "Clear All Filters"
                ) {
                    clearAllFilters()
                }
            }

            // Sort menu
            let isDefaultSort = (state.sortField == .added && state.sortDesc)
            Menu {
                ForEach(SortField.allCases) { f in
                    Button {
                        if state.sortField == f {
                            state.sortDesc.toggle()
                        } else {
                            state.sortField = f
                            state.sortDesc = (f == .added || f == .rating || f == .size)
                        }
                        Task { await state.refreshCatalog() }
                    } label: {
                        Label(
                            state.sortField == f ? "\(f.title) \(state.sortDesc ? "↓" : "↑")" : f.title,
                            systemImage: f.icon
                        )
                    }
                }
                Divider()
                Button {
                    state.sortDesc.toggle()
                    Task { await state.refreshCatalog() }
                } label: {
                    Label(
                        state.sortDesc ? "Descending" : "Ascending",
                        systemImage: state.sortDesc ? "arrow.down" : "arrow.up"
                    )
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11.5))
                    .foregroundColor(isDefaultSort ? PCTheme.textSecondary : PCTheme.accentWarm)
                    .frame(width: 26, height: 26)
                    .background(isDefaultSort ? PCTheme.cardBg : PCTheme.accentWarmSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isDefaultSort ? PCTheme.borderSubtle : PCTheme.accentWarm.opacity(0.35), lineWidth: 1)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointingHand()
            .help("Sort: \(state.sortField.title) (\(state.sortDesc ? "Descending" : "Ascending"))")

            // Preserve portrait / landscape aspect toggle
            PCIconButton(
                icon: "aspectratio",
                isActive: state.catalogOriginalAspect,
                activeColor: PCTheme.accentWarm,
                helpText: state.catalogOriginalAspect ? "Showing Original Portrait / Landscape Aspect" : "Showing Cropped Grid Thumbnails"
            ) {
                withAnimation(.easeInOut(duration: 0.16)) {
                    state.catalogOriginalAspect.toggle()
                }
            }

            // Isolated step-snapped card size slider (smooth resize without full-window redraws)
            CatalogCardSizeSlider(gridLayout: state.catalogGrid)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(PCTheme.panelBg.opacity(0.65))
    }

    private var filterPopoverContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Filter Catalog")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(PCTheme.textPrimary)
                Spacer()
                if activeFilterCount > 0 {
                    Button("Clear") {
                        clearAllFilters()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.accentWarm)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(PCTheme.textMuted)
                TextField("Filename, camera, AI tag...", text: $state.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .onSubmit { state.resignTextFocus() }
                    .onExitCommand { state.resignTextFocus() }
                    .onChange(of: state.searchText) { _, _ in
                        Task { await state.refreshCatalog() }
                    }
                if !state.searchText.isEmpty {
                    Button {
                        state.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(PCTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))

            HStack(spacing: 8) {
                Button {
                    state.rawOnly.toggle()
                    Task { await state.refreshCatalog() }
                } label: {
                    Text("RAW Only")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(state.rawOnly ? .black : PCTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(state.rawOnly ? PCTheme.accentWarm : PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(state.rawOnly ? Color.clear : PCTheme.borderSubtle, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .pointingHand()

                Button {
                    state.editedOnly.toggle()
                    Task { await state.refreshCatalog() }
                } label: {
                    Text("Edited Only")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(state.editedOnly ? .white : PCTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(state.editedOnly ? PCTheme.accentBlue : PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(state.editedOnly ? Color.clear : PCTheme.borderSubtle, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .pointingHand()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("MIN RATING")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.7)
                    .foregroundColor(PCTheme.textMuted)
                HStack(spacing: 4) {
                    ForEach(0...5, id: \.self) { r in
                        let active = state.minRating == r
                        Button {
                            state.minRating = r
                            Task { await state.refreshCatalog() }
                        } label: {
                            Text(r == 0 ? "Any" : "\(r)★")
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .foregroundColor(active ? .black : PCTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(active ? PCTheme.accentWarm : PCTheme.cardBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("FLAG")
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.7)
                    .foregroundColor(PCTheme.textMuted)
                HStack(spacing: 4) {
                    let flags: [(Int, String)] = [(-2, "Any"), (1, "Pick"), (-1, "Reject"), (0, "None")]
                    ForEach(flags, id: \.0) { val, title in
                        let active = state.flagFilter == val
                        Button {
                            state.flagFilter = val
                            Task { await state.refreshCatalog() }
                        } label: {
                            Text(title)
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .foregroundColor(active ? .black : PCTheme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(active ? PCTheme.accentWarm : PCTheme.cardBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 272)
        .background(PCTheme.panelBg)
    }
}

private struct CatalogCardSizeSlider: View {
    @ObservedObject var gridLayout: CatalogGridLayout

    var body: some View {
        Slider(value: $gridLayout.cardSize, in: 120...288, step: 8)
            .frame(width: 78)
            .controlSize(.mini)
            .pointingHand()
    }
}

struct CatalogPhotoCard: View, Equatable {
    static func == (lhs: CatalogPhotoCard, rhs: CatalogPhotoCard) -> Bool {
        lhs.photo == rhs.photo
            && lhs.isSelected == rhs.isSelected
            && lhs.isActive == rhs.isActive
            && lhs.cardSize == rhs.cardSize
            && lhs.originalAspect == rhs.originalAspect
            && lhs.thumbRevision == rhs.thumbRevision
            && lhs.showSelectionCheck == rhs.showSelectionCheck
            && lhs.showBurstBadge == rhs.showBurstBadge
    }

    let photo: PhotoItem
    let isSelected: Bool
    let isActive: Bool
    let cardSize: CGFloat
    var originalAspect: Bool = true
    var thumbRevision: Int = 0
    var showSelectionCheck: Bool = false
    var showBurstBadge: Bool = false
    var onToggleSelect: (() -> Void)? = nil
    var onToggleFav: (() -> Void)? = nil
    var onTogglePick: (() -> Void)? = nil
    var onToggleReject: (() -> Void)? = nil

    @State private var thumb: NSImage?
    @State private var isHovering = false

    private var frameHeight: CGFloat {
        originalAspect ? cardSize : cardSize * 0.74
    }

    private var isPortrait: Bool {
        if let img = thumb, img.size.height > 0, img.size.width > 0 {
            return img.size.height > img.size.width
        }
        return photo.height > photo.width
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(PCTheme.stageBg)

                if let img = thumb {
                    if originalAspect {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 4.5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5)
                                    .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
                            )
                            .padding(8)
                    } else {
                        Image(nsImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: cardSize, height: frameHeight)
                            .clipped()
                    }
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 24))
                        .foregroundColor(PCTheme.textMuted)
                }

                // Badges overlay
                VStack {
                    HStack {
                        if photo.isRaw {
                            Text(photo.formatName)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(PCTheme.accentWarm)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        } else {
                            Text(photo.formatName)
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(.white.opacity(0.9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(Color.black.opacity(0.55))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer()
                        if isHovering || (isSelected && showSelectionCheck) {
                            if let onToggleSelect {
                                Button(action: onToggleSelect) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(isSelected ? PCTheme.accentBlue : .white.opacity(0.9))
                                        .background(Circle().fill(Color.black.opacity(0.55)))
                                }
                                .buttonStyle(.plain)
                                .pointingHand()
                                .help(isSelected ? "Deselect (⌘-click)" : "Add to Selection (⌘-click)")
                            }
                        } else if photo.flag == 1 {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 10))
                                .foregroundColor(PCTheme.pickGreen)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                        } else if photo.flag == -1 {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.rejectRed)
                                .shadow(color: .black.opacity(0.6), radius: 2)
                        }
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        if photo.isEdited {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundColor(.white)
                                .padding(3.5)
                                .background(PCTheme.accentBlue.opacity(0.88))
                                .clipShape(Circle())
                        }
                        if showBurstBadge && photo.aiIsBurstBest {
                            Text("BEST")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 2)
                                .background(PCTheme.pickGreen)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer()
                        if isHovering {
                            // Hover quick-triage bar
                            HStack(spacing: 4) {
                                if let onTogglePick {
                                    Button(action: onTogglePick) {
                                        Image(systemName: "flag.fill")
                                            .font(.system(size: 9))
                                            .foregroundColor(photo.flag == 1 ? PCTheme.pickGreen : .white.opacity(0.88))
                                            .frame(width: 20, height: 20)
                                            .background(Color.black.opacity(0.65))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHand()
                                    .help("Pick (P)")
                                }
                                if let onToggleReject {
                                    Button(action: onToggleReject) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundColor(photo.flag == -1 ? PCTheme.rejectRed : .white.opacity(0.88))
                                            .frame(width: 20, height: 20)
                                            .background(Color.black.opacity(0.65))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHand()
                                    .help("Reject (X)")
                                }
                                if let onToggleFav {
                                    Button(action: onToggleFav) {
                                        Image(systemName: photo.isFavorite ? "heart.fill" : "heart")
                                            .font(.system(size: 9))
                                            .foregroundColor(photo.isFavorite ? .pink : .white.opacity(0.88))
                                            .frame(width: 20, height: 20)
                                            .background(Color.black.opacity(0.65))
                                            .clipShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHand()
                                    .help("Favorite (F)")
                                }
                            }
                            .transition(.opacity)
                        } else if photo.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10.5))
                                .foregroundColor(.pink)
                                .shadow(color: .black.opacity(0.7), radius: 2)
                        }
                    }
                }
                .padding(6)
            }
            .frame(width: cardSize, height: frameHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isActive ? PCTheme.accentWarm : (isSelected ? PCTheme.accentBlue : (isHovering ? Color.white.opacity(0.28) : PCTheme.borderSubtle)),
                            lineWidth: isActive || isSelected ? 2 : 1)
            )
            .opacity(photo.flag == -1 ? 0.45 : 1.0)
            .onHover { hovering in
                isHovering = hovering
            }

            HStack(spacing: 4) {
                Text(photo.filename)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.textPrimary)
                    .lineLimit(1)
                if isPortrait {
                    Image(systemName: "rectangle.portrait")
                        .font(.system(size: 8.5))
                        .foregroundColor(PCTheme.textMuted)
                        .help("Portrait")
                }
                Spacer(minLength: 2)
                if photo.rating > 0 {
                    HStack(spacing: 1) {
                        ForEach(1...photo.rating, id: \.self) { _ in
                            Image(systemName: "star.fill")
                                .font(.system(size: 7.5))
                                .foregroundColor(PCTheme.accentWarm)
                        }
                    }
                }
            }
            .frame(width: cardSize)
        }
        .task(id: "\(photo.thumbPath)#\(thumbRevision)") {
            let path = photo.thumbPath
            guard !path.isEmpty else { return }
            if let cached = ThumbnailCache.shared.image(forPath: path) {
                thumb = cached
                return
            }
            if let ns = await Task.detached(priority: .utility, operation: {
                NSImage(contentsOfFile: path)
            }).value {
                ThumbnailCache.shared.store(ns, forPath: path)
                thumb = ns
            }
        }
    }
}

private struct InspectorPreviewCard: View {
    let photo: PhotoItem
    let thumbRevision: Int
    @State private var thumb: NSImage?

    private var isPortrait: Bool {
        if let img = thumb, img.size.height > 0, img.size.width > 0 {
            return img.size.height > img.size.width
        }
        return photo.height > photo.width
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(PCTheme.stageBg)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(PCTheme.borderSubtle, lineWidth: 1))
                if let img = thumb {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .shadow(color: .black.opacity(0.48), radius: 7, y: 2)
                        .padding(8)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundColor(PCTheme.textMuted)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 176)

            HStack {
                Text(isPortrait ? "Portrait" : "Landscape")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(PCTheme.accentWarm)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PCTheme.accentWarmSoft)
                    .clipShape(Capsule())
                Spacer()
                if photo.width > 0 && photo.height > 0 {
                    Text("\(photo.width) × \(photo.height)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(PCTheme.textMuted)
                }
            }
        }
        .task(id: "\(photo.thumbPath)#\(thumbRevision)") {
            let path = photo.thumbPath
            guard !path.isEmpty else { return }
            if let cached = ThumbnailCache.shared.image(forPath: path) {
                thumb = cached
                return
            }
            if let ns = await Task.detached(priority: .utility, operation: {
                NSImage(contentsOfFile: path)
            }).value {
                ThumbnailCache.shared.store(ns, forPath: path)
                thumb = ns
            }
        }
    }
}

private struct CatalogInspectorView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let photo = state.activePhoto {
                    InspectorPreviewCard(photo: photo, thumbRevision: state.thumbnailRevision)

                    HistogramView(histogram: state.histogram)
                        .frame(height: 94)

                    Button {
                        state.selectPhoto(photo, openIn: .edit)
                    } label: {
                        Label("Edit", systemImage: "slider.horizontal.3")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(PCTheme.accentWarm)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()

                    // Rating & Flag strip
                    HStack {
                        HStack(spacing: 3) {
                            ForEach(1...5, id: \.self) { star in
                                Button {
                                    state.setRating(photo.rating == star ? 0 : star, for: [photo.id])
                                } label: {
                                    Image(systemName: star <= photo.rating ? "star.fill" : "star")
                                        .font(.system(size: 12))
                                        .foregroundColor(star <= photo.rating ? PCTheme.accentWarm : PCTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .pointingHand()
                            }
                        }
                        Spacer()
                        Button { state.toggleFavorite(for: photo.id) } label: {
                            Image(systemName: photo.isFavorite ? "heart.fill" : "heart")
                                .foregroundColor(photo.isFavorite ? .pink : PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        Button { state.setFlag(photo.flag == 1 ? 0 : 1, for: [photo.id]) } label: {
                            Image(systemName: "flag.fill")
                                .foregroundColor(photo.flag == 1 ? PCTheme.pickGreen : PCTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                    }
                    .padding(10)
                    .background(PCTheme.cardBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    // Exposure Pills strip (Focal · Aperture · Shutter · ISO)
                    if photo.iso > 0 || photo.aperture > 0 || photo.exposureTime > 0 {
                        HStack(spacing: 5) {
                            exposureChip(photo.formattedFocal)
                            exposureChip(photo.formattedAperture)
                            exposureChip(photo.formattedShutter)
                            exposureChip(photo.iso > 0 ? "ISO \(photo.iso)" : "—")
                        }
                    }

                    // Dominant Oklab 5-Color Palette Swatches (click to copy HEX)
                    if !state.paletteSwatches.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("COLOR PALETTE")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.8)
                                .foregroundColor(PCTheme.textMuted)
                            HStack(spacing: 6) {
                                ForEach(state.paletteSwatches) { sw in
                                    Button {
                                        state.copyHexToClipboard(sw.hexString)
                                    } label: {
                                        VStack(spacing: 3) {
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(sw.color)
                                                .frame(height: 26)
                                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.16), lineWidth: 1))
                                            Text(sw.hexString)
                                                .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                                                .foregroundColor(PCTheme.textMuted)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .pointingHand()
                                    .help("Copy \(sw.hexString)")
                                }
                            }
                        }
                        .padding(11)
                        .background(PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    // Location Mini-Map (EXIF GPS or GeoCLIP AI)
                    PhotoMiniMapCard(photo: photo)

                    // AI Auto-Catalog metadata & clickable tags
                    if photo.aiAnalyzed {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 5) {
                                Text("AI CATALOG")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundColor(PCTheme.textMuted)
                                Spacer()
                                if !photo.aiQualityBucket.isEmpty {
                                    Text(photo.aiQualityBucket)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(photo.aiQualityBucket == "Best" ? .black : .white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            photo.aiQualityBucket == "Best" ? PCTheme.pickGreen :
                                            (photo.aiQualityBucket == "Blurry" || photo.aiQualityBucket == "Blinked") ? PCTheme.rejectRed :
                                            PCTheme.elevatedBg
                                        )
                                        .clipShape(Capsule())
                                }
                            }
                            if !photo.aiCategory.isEmpty { infoRow("Category", photo.aiCategory) }
                            if !photo.aiLighting.isEmpty { infoRow("Lighting", photo.aiLighting) }
                            infoRow("Sharpness", "\(Int((photo.aiSharpness * 100).rounded()))%")
                            infoRow("Score", "\(Int((photo.aiAesthetic * 100).rounded()))%")
                            if photo.aiFaceCount > 0 {
                                infoRow("Faces", photo.aiEyesClosed ? "\(photo.aiFaceCount) (eyes closed)" : "\(photo.aiFaceCount)")
                            }
                            if !photo.aiTagList.isEmpty {
                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 56, maximum: 120), spacing: 4)],
                                    alignment: .leading,
                                    spacing: 4
                                ) {
                                    ForEach(photo.aiTagList, id: \.self) { tag in
                                        Button {
                                            state.searchText = tag
                                            Task { await state.refreshCatalog() }
                                        } label: {
                                            Text(tag)
                                                .font(.system(size: 9.5, weight: .medium))
                                                .foregroundColor(PCTheme.accentWarm)
                                                .lineLimit(1)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2.5)
                                                .frame(maxWidth: .infinity)
                                                .background(PCTheme.accentWarmSoft)
                                                .clipShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .pointingHand()
                                        .help("Filter by \"\(tag)\"")
                                    }
                                }
                                .padding(.top, 2)
                            }
                        }
                        .padding(11)
                        .background(PCTheme.cardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    // Metadata card
                    VStack(alignment: .leading, spacing: 7) {
                        Text("PHOTO INFO")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundColor(PCTheme.textMuted)

                        infoRow("File", photo.filename)
                        infoRow("Format", "\(photo.formatName)\(photo.isRaw ? " (RAW)" : "")")
                        infoRow("Dimensions", photo.width > 0 ? "\(photo.width) × \(photo.height)" : "—")
                        infoRow("Size", photo.formattedFileSize)
                        if !photo.dateTaken.isEmpty { infoRow("Date", photo.dateTaken) }
                        if !photo.cameraModel.isEmpty {
                            PCHairline()
                            infoRow("Camera", "\(photo.cameraMake) \(photo.cameraModel)".trimmingCharacters(in: .whitespaces))
                        }
                        if !photo.lensModel.isEmpty { infoRow("Lens", photo.lensModel) }
                    }
                    .padding(11)
                    .background(PCTheme.cardBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    Text("No selection")
                        .font(.system(size: 12))
                        .foregroundColor(PCTheme.textMuted)
                        .padding(.top, 24)
                }
            }
            .padding(12)
        }
        .background(PCTheme.panelBg)
    }

    private func exposureChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .foregroundColor(PCTheme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(PCTheme.borderSubtle, lineWidth: 1))
    }

    private func infoRow(_ key: String, _ val: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(.system(size: 11))
                .foregroundColor(PCTheme.textMuted)
                .frame(width: 68, alignment: .leading)
            Text(val)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(PCTheme.textPrimary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}
