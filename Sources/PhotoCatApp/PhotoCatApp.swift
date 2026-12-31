import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        VLMRetouchWorker.shared.shutdown()
    }
}

@main
struct PhotoCatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("PhotoCat") {
            MainContentView()
                .environmentObject(state)
                .environmentObject(state.thumbStore)
                .environmentObject(state.shortcutHints)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1120, minHeight: 720)
                .background(PCTheme.canvasBg)
                .alert("Catalog unavailable", isPresented: Binding(
                    get: { state.catalogError != nil },
                    set: { if !$0 { state.catalogError = nil } }
                )) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(state.catalogError ?? "")
                }
                .alert(
                    state.pendingBulkAction?.title ?? "",
                    isPresented: Binding(
                        get: { state.pendingBulkAction != nil },
                        set: { if !$0 { state.pendingBulkAction = nil } }
                    ),
                    presenting: state.pendingBulkAction
                ) { action in
                    Button(action.button, role: .destructive) { Task { await state.perform(action) } }
                    Button("Cancel", role: .cancel) {}
                } message: { action in
                    Text(action.message)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") { state.showSettingsPopover.toggle() }
                    .keyboardShortcut(",", modifiers: [.command])
            }

            CommandGroup(replacing: .newItem) {
                Button("Import Photos...") { state.openImportPhotosDialog() }
                    .keyboardShortcut("i", modifiers: [.command])
                Button("Import Folder...") { state.openImportFolderDialog() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Divider()
                Button("Export...") { state.showExportSheet = true }
                    .keyboardShortcut("e", modifiers: [.command])
                    .disabled(state.activePhoto == nil)
                Divider()
                Button("Import Preset (.pcpreset)...") { state.importPresetFile() }
                Button("Import 3D LUT (.cube)...") { state.importCubeLUT() }
                Divider()
                Button("Show Catalog Backups") { state.showCatalogBackups() }
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { state.undo() }
                    .keyboardShortcut("z", modifiers: [.command])
                    .disabled(!state.canUndo)
                Button("Redo") { state.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!state.canRedo)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                    .keyboardShortcut("x", modifiers: [.command])
                Button("Copy") {
                    _ = state.handleCopyShortcut(firstResponder: NSApp.keyWindow?.firstResponder)
                }
                .keyboardShortcut("c", modifiers: [.command])
                Button("Paste") {
                    _ = state.handlePasteShortcut(firstResponder: NSApp.keyWindow?.firstResponder)
                }
                .keyboardShortcut("v", modifiers: [.command])
                Button("Delete") { NSApp.sendAction(#selector(NSText.delete(_:)), to: nil, from: nil) }
                Divider()
                Button("Select All") {
                    state.handleSelectAllShortcut(firstResponder: NSApp.keyWindow?.firstResponder)
                }
                .keyboardShortcut("a", modifiers: [.command])
                Button("Deselect All") {
                    state.deselectAllPhotos()
                }
                .keyboardShortcut("d", modifiers: [.command])
                Button("Find...") {
                    state.mode = .catalog
                    state.showFilterPopover = true
                }
                .keyboardShortcut("f", modifiers: [.command])
                Button("Invert Selection") {
                    state.invertSelection()
                }
            }

            CommandMenu("Adjust") {
                Button("AI Auto Enhance") { state.applyAIAuto() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                    .disabled(state.activePhoto == nil || !state.aiAvailable)
                Divider()
                Button("Auto White Balance") { state.applyAutoWhiteBalance() }
                    .disabled(state.activePhoto == nil)
                Button("White Balance Eyedropper") {
                    state.ensureActivePhotoLoaded()
                    state.mode = .edit
                    state.isPickingWB.toggle()
                }
                .keyboardShortcut("w", modifiers: [.option])
                .disabled(state.activePhoto == nil)
                Divider()
                Button("Create Snapshot") { state.createSnapshot() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(state.activePhoto == nil)
                Button("Copy Image to Clipboard") { state.copyImageToClipboard() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(state.activePhoto == nil)
                Divider()
                Button("Copy Adjustments") { state.copyAdjustments() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(state.activePhoto == nil)
                Button("Paste Adjustments") { state.pasteAdjustments(toSelectedInCatalog: true) }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                    .disabled(state.clipboardParams == nil)
                Button("Sync Adjustments...") { state.openSyncSheet() }
                    .keyboardShortcut("s", modifiers: [.command, .shift, .option])
                    .disabled(state.activePhoto == nil)
                Button("Match Total Exposure") { state.matchExposureAcrossBatch() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
                    .disabled(state.activePhoto == nil)
                Button("Reset Adjustments") { state.resetAllEdits() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(state.activePhoto == nil)
            }

            CommandMenu("Photo") {
                Button("Pick") { state.setFlag(1) }
                    .keyboardShortcut("p", modifiers: [])
                Button("Reject") { state.setFlag(-1) }
                    .keyboardShortcut("x", modifiers: [])
                Button("Clear Flag") { state.setFlag(0) }
                    .keyboardShortcut("u", modifiers: [])
                Button("Toggle Favorite") { state.toggleFavorite() }
                    .keyboardShortcut("f", modifiers: [])
                Button(state.autoAdvanceCulling ? "Disable Auto-Advance" : "Enable Auto-Advance") {
                    state.autoAdvanceCulling.toggle()
                }
                .keyboardShortcut("a", modifiers: [.shift])
                Divider()
                ForEach(0...5, id: \.self) { stars in
                    Button("Rate \(stars) Star\(stars == 1 ? "" : "s")") {
                        state.setRating(stars)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: [])
                }
                Divider()
                Button("Create Virtual Copy") { state.createVirtualCopy() }
                    .keyboardShortcut("'", modifiers: [.command])
                    .disabled(state.activePhoto == nil)
                Button("Save XMP Sidecar") { state.saveXMPSidecar() }
                    .disabled(state.activePhoto == nil)
                Button("Load XMP Sidecar") { state.loadXMPSidecar() }
                    .disabled(state.activePhoto == nil)
                Button("Super Resolution 2× (Save Copy)") { state.exportSuperResolutionCopy(scale: 2) }
                    .disabled(state.activePhoto == nil || state.isRunningSuperRes)
                Divider()
                Button("Detect Location (GeoCLIP)") { state.detectLocationForActivePhoto() }
                    .disabled(state.activePhoto == nil)
                Button("Clear Location") { state.request(.clearLocation) }
                    .disabled(state.selectedPhotoIDs.isEmpty && state.activePhoto == nil)
                Button("Clear Edits") { state.request(.clearEdits) }
                    .disabled(state.selectedPhotoIDs.isEmpty && state.activePhoto == nil)
                Button("Organize All by Location...") { state.organizePhotosByLocation() }
                    .disabled(state.isOrganizingGeo)
                Button("AI Magic Studio (Enhance & Cull All)...") { state.showAIMagicSheet = true }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(state.counts.all == 0)
                Button("AI Auto-Catalog by Criteria...") { state.showAICatalogSheet = true }
                    .disabled(state.isOrganizingAI)
                Button("Open Locations Map...") { state.showMapSheet = true }
                Divider()
                Button("Previous Photo") { state.navigatePhoto(delta: -1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("Next Photo") { state.navigatePhoto(delta: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("Previous Filter") { state.navigatePreset(delta: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled(state.mode == .catalog || state.activePhoto == nil || state.presets.isEmpty)
                Button("Next Filter") { state.navigatePreset(delta: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(state.mode == .catalog || state.activePhoto == nil || state.presets.isEmpty)
            }

            CommandMenu("View") {
                Button("Grid View") { state.mode = .catalog }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("Open Photo") {
                    state.ensureActivePhotoLoaded()
                    state.mode = .edit
                }
                .keyboardShortcut("2", modifiers: [.command])
                Divider()
                Button("Toggle Before / After Split") { state.showBeforeAfterSplit.toggle() }
                    .keyboardShortcut("\\", modifiers: [])
                Button("Toggle Clipping Overlay") { state.showClippingOverlay.toggle() }
                    .keyboardShortcut("j", modifiers: [])
                Button("Toggle Focus Mask") { state.showFocusMask.toggle() }
                    .keyboardShortcut("f", modifiers: [.option])
                Button("Compare Side-by-Side") { state.toggleCompareMode() }
                    .keyboardShortcut("c", modifiers: [])
                Button("Toggle Sidebar") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showSidebar.toggle()
                    }
                }
                .keyboardShortcut("s", modifiers: [.option, .command])
                Button("Toggle Right Panel") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showInspector.toggle()
                    }
                }
                .keyboardShortcut("i", modifiers: [.option, .command])
                Button("Toggle Filmstrip") {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        state.showFilmstrip.toggle()
                    }
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Button("Zoom to Fit") { state.resetZoom() }
                    .keyboardShortcut("0", modifiers: [.command])
                Button("Zoom In") { state.setZoom(state.zoomScale * 1.25) }
                    .keyboardShortcut("=", modifiers: [.command])
                Button("Zoom Out") { state.setZoom(state.zoomScale / 1.25) }
                    .keyboardShortcut("-", modifiers: [.command])
            }
        }
    }
}

struct MainContentView: View {
    @EnvironmentObject var state: AppState
    @State private var showNewAlbumPopover = false
    @State private var newAlbumName = ""
    @State private var sidebarWidth: Double = {
        let v = UserDefaults.standard.double(forKey: "photocat.sidebarWidth")
        return v > 0 ? v : 208
    }()
    @State private var rightPanelWidth: Double = {
        let v = UserDefaults.standard.double(forKey: "photocat.rightPanelWidth")
        return v > 0 ? v : 304
    }()
    @State private var filmstripHeight: Double = {
        let v = UserDefaults.standard.double(forKey: "photocat.filmstripHeight")
        return v > 0 ? v : 86
    }()

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TopToolbarView()
                    .zIndex(30)
                PCHairline()

                // Single unified 3-column workspace: Left Sidebar | Center (Grid or Photo) | Right Panel
                GeometryReader { geo in
                    let maxSidebar = Double(min(280, max(172, geo.size.width * 0.28)))
                    let maxRight = Double(min(420, max(268, geo.size.width * 0.38)))
                    let maxFilmstrip = Double(min(200, max(64, geo.size.height * 0.34)))
                    let effSidebarW = CGFloat(min(max(sidebarWidth, 172), maxSidebar))
                    let effRightW = CGFloat(min(max(rightPanelWidth, 268), maxRight))
                    let effFilmstripH = CGFloat(min(max(filmstripHeight, 64), maxFilmstrip))

                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            if state.showSidebar {
                                CatalogSidebarView(
                                    showNewAlbumPopover: $showNewAlbumPopover,
                                    newAlbumName: $newAlbumName
                                )
                                .frame(width: effSidebarW)
                                .transition(.move(edge: .leading))

                                PanelResizeHandle(
                                    axis: .horizontal,
                                    value: $sidebarWidth,
                                    range: 172...maxSidebar,
                                    defaultValue: 208,
                                    direction: 1,
                                    onCommit: { UserDefaults.standard.set(sidebarWidth, forKey: "photocat.sidebarWidth") }
                                )
                                .zIndex(20)
                            }

                            // Center stage: Grid or Single Photo Canvas (mount only the active view)
                            Group {
                                if state.mode == .catalog {
                                    CatalogView()
                                } else if state.isCompareMode {
                                    CompareCanvasView(viewport: state.viewport, displayStore: state.displayStore)
                                } else {
                                    PhotoCanvasView(viewport: state.viewport, displayStore: state.displayStore)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                            // Unified Right Panel (resizable; mounts only active panel)
                            if state.showInspector {
                                PanelResizeHandle(
                                    axis: .horizontal,
                                    value: $rightPanelWidth,
                                    range: 268...maxRight,
                                    defaultValue: 304,
                                    direction: -1,
                                    onCommit: { UserDefaults.standard.set(rightPanelWidth, forKey: "photocat.rightPanelWidth") }
                                )
                                .zIndex(20)

                                Group {
                                    if state.mode == .catalog {
                                        CatalogInspectorView()
                                    } else {
                                        EditPanelView()
                                    }
                                }
                                .frame(width: effRightW)
                                .background(PCTheme.panelBg)
                                .transition(.move(edge: .trailing))
                            }
                        }

                        // Full-width resizable bottom filmstrip when viewing a photo
                        if state.mode != .catalog && state.showFilmstrip {
                            PanelResizeHandle(
                                axis: .vertical,
                                value: $filmstripHeight,
                                range: 64...maxFilmstrip,
                                defaultValue: 86,
                                direction: -1,
                                onCommit: { UserDefaults.standard.set(filmstripHeight, forKey: "photocat.filmstripHeight") }
                            )
                            .zIndex(20)

                            FilmstripView(
                                store: state.filmstripStore,
                                height: effFilmstripH,
                                palette: PCThemeStore.shared.palette
                            )
                            .equatable()
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
            }
            .background(PCTheme.canvasBg)
            .onAppear {
                DispatchQueue.main.async {
                    state.resignTextFocus()
                }
            }
            .onChange(of: state.mode) { _, newMode in
                state.resignTextFocus()
                if newMode == .catalog {
                    state.zoomTiles.releaseFullResMemory()
                }
            }

            if state.isImporting {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(state.importTotal > 0
                                 ? "Importing \(state.importProcessed) / \(state.importTotal)"
                                 : "Scanning files...")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)
                            Text(state.importCurrentFile)
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if state.importTotal > 0 {
                            ProgressView(value: Double(state.importProcessed), total: Double(max(1, state.importTotal)))
                                .progressViewStyle(.linear)
                                .tint(PCTheme.accentWarm)
                                .frame(width: 260)
                        }
                    }
                    Button("Cancel") {
                        state.cancelImport()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial.opacity(0.95))
                .background(Color.black.opacity(0.62))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderStrong, lineWidth: 1))
                .padding(.bottom, (state.mode == .catalog || !state.showFilmstrip) ? 18 : 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if state.isOrganizingAI {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(state.aiOrganizeTotal > 0
                                 ? "AI Cataloging \(state.aiOrganizeProgress) / \(state.aiOrganizeTotal)"
                                 : "AI Cataloging...")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)
                            Text(state.aiOrganizeStatus)
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if state.aiOrganizeTotal > 0 {
                            ProgressView(value: Double(state.aiOrganizeProgress), total: Double(max(1, state.aiOrganizeTotal)))
                                .progressViewStyle(.linear)
                                .tint(PCTheme.accentWarm)
                                .frame(width: 240)
                        }
                    }
                    Button("Cancel") {
                        state.cancelAIAutoCatalog()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial.opacity(0.95))
                .background(Color.black.opacity(0.62))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderStrong, lineWidth: 1))
                .padding(.bottom, (state.mode == .catalog || !state.showFilmstrip) ? 18 : 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if state.isOrganizingGeo {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(state.geoTotal > 0
                                 ? "Locating \(state.geoProgress) / \(state.geoTotal)"
                                 : "Scanning locations...")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)
                            Text(state.geoStatusText)
                                .font(.system(size: 11))
                                .foregroundColor(PCTheme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if state.geoTotal > 0 {
                            ProgressView(value: Double(state.geoProgress), total: Double(max(1, state.geoTotal)))
                                .progressViewStyle(.linear)
                                .tint(PCTheme.accentWarm)
                                .frame(width: 240)
                        }
                    }
                    Button("Cancel") {
                        state.cancelGeoOrganize()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(PCTheme.elevatedBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial.opacity(0.95))
                .background(Color.black.opacity(0.62))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderStrong, lineWidth: 1))
                .padding(.bottom, (state.mode == .catalog || !state.showFilmstrip) ? 18 : 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let msg = state.statusMessage {
                Text(msg)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.ultraThinMaterial.opacity(0.95))
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(PCTheme.borderStrong, lineWidth: 1))
                    // Above the selection bar, which sits at the bottom of the grid
                    .padding(.bottom, state.mode == .catalog
                        ? (state.selectedPhotoIDs.count > 1 ? 64 : 18)
                        : (state.showFilmstrip ? 96 : 18))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            FloatingShortcutBar(
                mode: state.mode,
                hasFilmstrip: state.showFilmstrip,
                hasBottomHUD: state.mode != .catalog || state.selectedPhotoIDs.count > 1
            )
                .zIndex(45)

            if !state.showAIMagicSheet && !state.isImporting && !state.isOrganizingAI && !state.isOrganizingGeo {
                let pillBottomPad: CGFloat = (state.mode != .catalog && state.showFilmstrip)
                    ? 96
                    : (state.mode == .catalog && state.selectedPhotoIDs.count > 1 ? 64 : 18)
                AIMagicBottomProgressPill(
                    batchProgress: state.batchProgress,
                    bottomPadding: pillBottomPad,
                    onOpen: { state.showAIMagicSheet = true },
                    onCancel: { state.cancelAIMagicBatch() }
                )
                .zIndex(44)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .animation(.easeOut(duration: 0.18), value: state.statusMessage)
        .animation(.easeOut(duration: 0.18), value: state.isImporting)
        .animation(.easeOut(duration: 0.18), value: state.isOrganizingGeo)
        .animation(.easeOut(duration: 0.18), value: state.isOrganizingAI)
        .sheet(isPresented: $state.showExportSheet) {
            ExportSheetView()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showSavePresetSheet) {
            SavePresetSheet()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showMapSheet) {
            CatalogMapSheet()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showSyncSheet) {
            SyncSettingsSheetView()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showAICatalogSheet) {
            AICatalogSheetView()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showAIMagicSheet) {
            AIMagicSheetView(batchProgress: state.batchProgress)
                .environmentObject(state)
        }
        .sheet(item: $state.geoCorrectionContext) { ctx in
            GeoCorrectionSheetView(context: ctx)
                .environmentObject(state)
        }
    }
}

private struct AIMagicBottomProgressPill: View {
    @ObservedObject var batchProgress: BatchProgressState
    let bottomPadding: CGFloat
    let onOpen: () -> Void
    let onCancel: () -> Void

    var body: some View {
        if batchProgress.aiMagicRunning {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(batchProgress.aiMagicTotal > 0
                             ? "AI Magic \(batchProgress.aiMagicProgress) / \(batchProgress.aiMagicTotal)"
                             : "AI Magic...")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .monospacedDigit()
                        Text(batchProgress.aiMagicStatus)
                            .font(.system(size: 11))
                            .foregroundColor(PCTheme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if batchProgress.aiMagicTotal > 0 {
                        ProgressView(value: Double(batchProgress.aiMagicProgress), total: Double(max(1, batchProgress.aiMagicTotal)))
                            .progressViewStyle(.linear)
                            .tint(PCTheme.accentWarm)
                            .frame(width: 240)
                    }
                }
                Button("Open") {
                    PCHaptics.tap()
                    onOpen()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(PCTheme.accentForeground)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(PCTheme.accentWarm)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .buttonStyle(.plain)
                .pointingHand()
                Button("Cancel") {
                    PCHaptics.alignment()
                    onCancel()
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(PCTheme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(PCTheme.elevatedBg)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .buttonStyle(.plain)
                .pointingHand()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial.opacity(0.95))
            .background(Color.black.opacity(0.62))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(PCTheme.borderStrong, lineWidth: 1))
            .padding(.bottom, bottomPadding)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .animation(.easeOut(duration: 0.18), value: batchProgress.aiMagicRunning)
        }
    }
}
