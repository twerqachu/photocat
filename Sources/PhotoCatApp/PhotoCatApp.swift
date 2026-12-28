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
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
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
                Button("Copy") { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) }
                    .keyboardShortcut("c", modifiers: [.command])
                Button("Paste") { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }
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
                Button("Paste Adjustments") { state.pasteAdjustments(toSelectedInCatalog: state.mode == .catalog) }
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
                Button("Detect Location (GeoCLIP)") { state.detectLocationForActivePhoto() }
                    .disabled(state.activePhoto == nil)
                Button("Clear Location") { state.clearLocation() }
                    .disabled(state.selectedPhotoIDs.isEmpty && state.activePhoto == nil)
                Button("Clear Edits") { state.clearEdits() }
                    .disabled(state.selectedPhotoIDs.isEmpty && state.activePhoto == nil)
                Button("Organize All by Location...") { state.organizePhotosByLocation() }
                    .disabled(state.isOrganizingGeo)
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
                Button("Catalog") { state.mode = .catalog }
                    .keyboardShortcut("1", modifiers: [.command])
                Button("Edit") {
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
    @State private var hasEnteredWorkspace = false
    @State private var hasVisitedEdit = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                TopToolbarView()
                    .zIndex(30)
                PCHairline()

                ZStack {
                    CatalogView()
                        .opacity(state.mode == .catalog ? 1 : 0)
                        .allowsHitTesting(state.mode == .catalog)
                        .accessibilityHidden(state.mode != .catalog)

                    if hasEnteredWorkspace || state.mode != .catalog {
                        HStack(spacing: 0) {
                            VStack(spacing: 0) {
                                if state.isCompareMode {
                                    CompareCanvasView(viewport: state.viewport)
                                } else {
                                    PhotoCanvasView(viewport: state.viewport)
                                }
                                if state.showFilmstrip {
                                    PCHairline()
                                    FilmstripView()
                                        .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                            PCHairline(vertical: true)
                            if hasVisitedEdit || state.mode == .edit {
                                EditPanelView()
                                    .frame(width: 324)
                            }
                        }
                        .opacity(state.mode != .catalog ? 1 : 0)
                        .allowsHitTesting(state.mode != .catalog)
                        .accessibilityHidden(state.mode == .catalog)
                    }
                }
            }
            .background(PCTheme.canvasBg)
            .onAppear {
                if state.mode != .catalog {
                    hasEnteredWorkspace = true
                    if state.mode == .edit { hasVisitedEdit = true }
                }
                DispatchQueue.main.async {
                    state.resignTextFocus()
                }
            }
            .onChange(of: state.mode) { _, newMode in
                state.resignTextFocus()
                if newMode == .catalog {
                    state.zoomTiles.releaseFullResMemory()
                } else {
                    hasEnteredWorkspace = true
                    if newMode == .edit { hasVisitedEdit = true }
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
                    .padding(.bottom, (state.mode == .catalog || !state.showFilmstrip) ? 18 : 96)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            FloatingShortcutBar(
                mode: state.mode,
                hasFilmstrip: state.showFilmstrip,
                hasBottomHUD: state.mode != .catalog || state.selectedPhotoIDs.count > 1
            )
                .zIndex(45)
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
        .sheet(item: $state.geoCorrectionContext) { ctx in
            GeoCorrectionSheetView(context: ctx)
                .environmentObject(state)
        }
    }
}
