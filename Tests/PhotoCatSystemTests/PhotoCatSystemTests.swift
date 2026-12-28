import CoreGraphics
import CPhotoCatCore
import Foundation
@testable import PhotoCatApp
import XCTest

final class PhotoCatSystemTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photocat-systest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Helpers

    @MainActor
    private func makeIsolatedAppState(subpath: String = "catalog") -> (AppState, CatalogBridge, URL, URL) {
        let dir = tempDir.appendingPathComponent(subpath, isDirectory: true)
        let dbURL = dir.appendingPathComponent("catalog.sqlite3")
        let thumbsURL = dir.appendingPathComponent("thumbs", isDirectory: true)
        let cat = CatalogBridge(dbURL: dbURL, thumbDirURL: thumbsURL)
        let state = AppState(catalog: cat, autoBootstrap: false)
        return (state, cat, dbURL, thumbsURL)
    }

    private func writeSyntheticImage(
        to url: URL,
        width: Int = 320,
        height: Int = 240,
        format: Int32 = Int32(PC_EXPORT_JPEG),
        brightness: Float = 0.45,
        checkerboard: Bool = false,
        gradient: Bool = false
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var ptr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(width), Int32(height), &ptr), PC_OK)
        guard let img = ptr else {
            throw NSError(domain: "PhotoCatSystemTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "pc_image_create failed"])
        }
        defer { pc_image_free(img) }

        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let r: Float
                let g: Float
                let b: Float
                if checkerboard {
                    let v: Float = (((x / 2) + (y / 2)) % 2 == 0) ? 0.08 : 0.92
                    r = v; g = v; b = v
                } else if gradient {
                    r = Float(x) / Float(max(1, width - 1))
                    g = Float(y) / Float(max(1, height - 1))
                    b = 0.55
                } else {
                    let ripple = 0.04 * sinf(Float(x) * 0.08) * cosf(Float(y) * 0.08)
                    r = min(1, max(0, brightness + ripple))
                    g = min(1, max(0, brightness * 0.98 + ripple))
                    b = min(1, max(0, brightness * 0.94 + ripple))
                }
                img.pointee.pixels[idx + 0] = r
                img.pointee.pixels[idx + 1] = g
                img.pointee.pixels[idx + 2] = b
                img.pointee.pixels[idx + 3] = 1.0
            }
        }

        var opts = pc_export_options_t(
            format: format,
            quality: 94,
            bit_depth: 8,
            resize_mode: Int32(PC_RESIZE_NONE),
            resize_value: 0,
            color_space: Int32(PC_CS_SRGB)
        )
        let st = url.path.withCString { pc_image_export(img, $0, &opts) }
        XCTAssertEqual(st, PC_OK, "Failed exporting synthetic image to \(url.path)")
    }

    private func importURLs(_ urls: [URL], into cat: CatalogBridge) async -> [Int64] {
        var ids: [Int64] = []
        for u in urls {
            guard let (exif, thumbPath) = CatalogBridge.prepareImport(path: u.path, thumbDir: cat.thumbDirURL.path) else {
                XCTFail("prepareImport failed for \(u.path)")
                continue
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: thumbPath), "Thumbnail missing at \(thumbPath)")
            if let id = await cat.upsertPrepared(path: u.path, exif: exif, thumbPath: thumbPath) {
                ids.append(id)
            } else {
                XCTFail("upsertPrepared failed for \(u.path)")
            }
        }
        return ids
    }

    @MainActor
    private func waitUntil(
        timeout: TimeInterval = 8.0,
        pollMs: UInt64 = 15,
        _ condition: @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: pollMs * 1_000_000)
        }
        return await condition()
    }

    private func copyCString<T>(_ str: String, into tuple: inout T) {
        let utf8 = Array(str.utf8)
        withUnsafeMutableBytes(of: &tuple) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            let n = min(utf8.count, raw.count - 1)
            if n > 0 {
                raw.baseAddress!.copyMemory(from: utf8, byteCount: n)
            }
        }
    }

    private func readCString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix(while: { $0 != 0 })
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    // MARK: - 1. Import -> Cull -> Filter -> Album -> Restart Persistence

    @MainActor
    func testE2EImportCullFilterAndPersistenceAcrossRestart() async throws {
        let (state, cat, dbURL, thumbsURL) = makeIsolatedAppState()
        let shoot = tempDir.appendingPathComponent("shoot", isDirectory: true)
        let specs: [(String, Int32)] = [
            ("frame_01.jpg", Int32(PC_EXPORT_JPEG)),
            ("frame_02.png", Int32(PC_EXPORT_PNG)),
            ("frame_03.tif", Int32(PC_EXPORT_TIFF)),
            ("frame_04.webp", Int32(PC_EXPORT_WEBP)),
            ("frame_05.jpg", Int32(PC_EXPORT_JPEG)),
            ("frame_06.jpg", Int32(PC_EXPORT_JPEG))
        ]
        var urls: [URL] = []
        for (name, fmt) in specs {
            let u = shoot.appendingPathComponent(name)
            try writeSyntheticImage(to: u, width: 256, height: 192, format: fmt, brightness: 0.5)
            urls.append(u)
        }

        let ids = await importURLs(urls, into: cat)
        XCTAssertEqual(ids.count, 6)

        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 6)
        XCTAssertEqual(state.counts.all, 6)

        // Sort deterministically by filename for predictable navigation assertions
        let p0 = state.photos.first { $0.filename == "frame_01.jpg" }!
        let p1 = state.photos.first { $0.filename == "frame_02.png" }!
        let p2 = state.photos.first { $0.filename == "frame_03.tif" }!

        // Culling: pick 2, reject 1, favorite 1, rate 5★ and 3★
        state.setFlag(1, for: [p0.id, p1.id])
        state.setFlag(-1, for: [p2.id])
        state.toggleFavorite(for: p0.id)
        state.setRating(5, for: [p0.id])
        state.setRating(3, for: [p1.id])

        // Album creation & membership
        state.createAlbum(name: "Hero Selects")
        let albumReady = await waitUntil { state.albums.contains { $0.name == "Hero Selects" } }
        XCTAssertTrue(albumReady, "Album 'Hero Selects' did not appear")
        let album = state.albums.first { $0.name == "Hero Selects" }!
        state.addPhotos([p0.id, p1.id], toAlbum: album.id)
        let albumPopulated = await waitUntil {
            (state.albums.first { $0.id == album.id }?.count ?? 0) == 2
        }
        XCTAssertTrue(albumPopulated, "Expected 2 photos in 'Hero Selects'")

        // Filmstrip triage filters
        state.filmstripFilter = .picks
        XCTAssertEqual(state.filmstripPhotos.count, 2)
        state.filmstripFilter = .rated
        XCTAssertEqual(state.filmstripPhotos.count, 2)
        state.filmstripFilter = .unflagged
        XCTAssertEqual(state.filmstripPhotos.count, 3)

        // Navigation respects active filmstripFilter (.picks)
        state.filmstripFilter = .picks
        let pickIDs = state.filmstripPhotos.map(\.id)
        XCTAssertEqual(pickIDs.count, 2)
        state.selectPhoto(state.filmstripPhotos[0], openIn: .edit)
        XCTAssertEqual(state.activePhotoID, pickIDs[0])
        state.navigatePhoto(delta: 1)
        XCTAssertEqual(state.activePhotoID, pickIDs[1])

        // Simulate full app restart with a fresh CatalogBridge & AppState on same DB
        let cat2 = CatalogBridge(dbURL: dbURL, thumbDirURL: thumbsURL)
        let state2 = AppState(catalog: cat2, autoBootstrap: false)
        await state2.refreshCatalog()

        XCTAssertEqual(state2.photos.count, 6)
        XCTAssertEqual(state2.counts.picks, 2)
        XCTAssertEqual(state2.counts.rejected, 1)
        XCTAssertEqual(state2.counts.favorites, 1)
        XCTAssertEqual(state2.photos.first { $0.id == p0.id }?.rating, 5)
        XCTAssertEqual(state2.photos.first { $0.id == p1.id }?.rating, 3)
        XCTAssertEqual(state2.albums.first { $0.name == "Hero Selects" }?.count, 2)
    }

    // MARK: - 2. Edit Pipeline -> Undo/Redo -> Snapshots -> DB Persistence

    @MainActor
    func testE2EEditPipelineUndoRedoSnapshotsAndPersistence() async throws {
        let (state, cat, dbURL, thumbsURL) = makeIsolatedAppState()
        let imgURL = tempDir.appendingPathComponent("edit_target.jpg")
        try writeSyntheticImage(to: imgURL, width: 320, height: 240, brightness: 0.45, gradient: true)

        let ids = await importURLs([imgURL], into: cat)
        let photoID = try XCTUnwrap(ids.first)
        await state.refreshCatalog()
        state.selectPhoto(state.photos[0], openIn: .edit)

        let loaded = await waitUntil { state.renderedImage != nil && state.originalImage != nil }
        XCTAssertTrue(loaded, "Initial photo render timed out")

        // Apply multi-tool adjustments
        state.updateParams({ p in
            p.exposure = 0.6
            p.contrast = 22
            p.temperature = 18
            p.structure_amount = 30
            p.vibrance = 25
            p.vignette_amount = -25
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_STRUCTURE | PC_TOOL_COLOR | PC_TOOL_VIGNETTE)
        }, commit: true)

        state.createSnapshot(name: "Warm Base")
        let snap1Ready = await waitUntil { state.snapshots.count == 1 }
        XCTAssertTrue(snap1Ready)

        // Second mutation
        state.updateParams({ p in
            p.exposure = -0.8
            p.bw_enabled = 1
            p.enabled_tools |= UInt32(PC_TOOL_BW)
        }, commit: true)

        state.createSnapshot(name: "B&W Mood")
        let snap2Ready = await waitUntil { state.snapshots.count == 2 }
        XCTAssertTrue(snap2Ready)

        // Undo & Redo
        XCTAssertTrue(state.canUndo)
        state.undo()
        XCTAssertEqual(state.editParams.exposure, 0.6, accuracy: 0.001)
        XCTAssertEqual(state.editParams.bw_enabled, 0)

        XCTAssertTrue(state.canRedo)
        state.redo()
        XCTAssertEqual(state.editParams.exposure, -0.8, accuracy: 0.001)
        XCTAssertEqual(state.editParams.bw_enabled, 1)

        // History timeline one-click rollback & jump forward
        let steps = state.editHistorySteps
        XCTAssertGreaterThanOrEqual(steps.count, 3)
        state.revertToHistoryIndex(0)
        XCTAssertEqual(state.editParams.exposure, 0.0, accuracy: 0.001)
        state.revertToHistoryIndex(steps.count - 1)
        XCTAssertEqual(state.editParams.exposure, -0.8, accuracy: 0.001)
        XCTAssertEqual(state.editParams.bw_enabled, 1)

        // Restore snapshot "Warm Base"
        let warmSnap = try XCTUnwrap(state.snapshots.first { $0.name == "Warm Base" })
        state.applySnapshot(warmSnap)
        XCTAssertEqual(state.editParams.exposure, 0.6, accuracy: 0.001)
        XCTAssertEqual(state.editParams.bw_enabled, 0)

        // Wait for debounced SQLite save (0.35s) on DispatchQueue.main
        try? await Task.sleep(for: .milliseconds(550))

        // Reopen DB in a fresh CatalogBridge and confirm persistence
        let cat2 = CatalogBridge(dbURL: dbURL, thumbDirURL: thumbsURL)
        let (reloaded, _, _) = await cat2.loadEdits(photoID: photoID)
        XCTAssertEqual(reloaded.exposure, 0.6, accuracy: 0.001)
        XCTAssertEqual(reloaded.contrast, 22, accuracy: 0.001)
        XCTAssertEqual(reloaded.temperature, 18, accuracy: 0.001)
        XCTAssertEqual(reloaded.structure_amount, 30, accuracy: 0.001)
        XCTAssertEqual(reloaded.vignette_amount, -25, accuracy: 0.001)
        let persistedSnaps = await cat2.fetchSnapshots(photoID: photoID)
        XCTAssertEqual(persistedSnaps.count, 2)

        // Reset restores identity
        state.resetAllEdits()
        XCTAssertTrue(state.editParams.isIdentity)
    }

    // MARK: - 3. Selective Copy/Paste, Batch Sync & Match Total Exposure

    @MainActor
    func testE2ESelectiveCopyPasteBatchSyncAndMatchExposure() async throws {
        let (state, cat, _, _) = makeIsolatedAppState()
        let heroURL = tempDir.appendingPathComponent("hero.jpg")
        let darkURL = tempDir.appendingPathComponent("dark.jpg")
        let brightURL = tempDir.appendingPathComponent("bright.jpg")
        try writeSyntheticImage(to: heroURL, width: 256, height: 192, brightness: 0.45)
        try writeSyntheticImage(to: darkURL, width: 256, height: 192, brightness: 0.14)
        try writeSyntheticImage(to: brightURL, width: 256, height: 192, brightness: 0.78)

        _ = await importURLs([heroURL, darkURL, brightURL], into: cat)
        await state.refreshCatalog()
        let hero = state.photos.first { $0.filename == "hero.jpg" }!
        let dark = state.photos.first { $0.filename == "dark.jpg" }!
        let bright = state.photos.first { $0.filename == "bright.jpg" }!

        // Seed unique Crop + Dodge & Burn on target photos (must NOT be clobbered by default sync)
        for targetID in [dark.id, bright.id] {
            var p = pc_edit_params_t.makeDefault()
            p.crop_x = 0.12
            p.crop_w = 0.76
            p.dodge_burn_count = 1
            p.dodge_burn_strokes.0 = pc_db_stroke_t(x: 0.5, y: 0.5, radius: 0.1, strength: 0.3)
            p.enabled_tools |= UInt32(PC_TOOL_CROP | PC_TOOL_DODGE_BURN)
            cat.saveEdits(photoID: targetID, params: p, presetID: 0, presetAmount: 1.0)
        }

        // Select hero and wait for fast preview + scene analysis
        state.selectPhoto(hero, openIn: .edit)
        let heroLoaded = await waitUntil { state.activePhotoID == hero.id && state.sceneAnalysis != nil }
        XCTAssertTrue(heroLoaded)

        state.updateParams({ p in
            p.temperature = 24
            p.contrast = 18
            p.saturation = 20
            p.lut_builtin_id = 2
            p.lut_amount = 65
            p.crop_x = 0.05
            p.crop_w = 0.90
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_COLOR | PC_TOOL_MOOD | PC_TOOL_CROP)
        }, commit: true)

        // Verify modifiedGroups() detection
        let mods = state.editParams.modifiedGroups()
        XCTAssertTrue(mods.whiteBalance)
        XCTAssertTrue(mods.exposureAndTone)
        XCTAssertTrue(mods.colorAndHSL)
        XCTAssertTrue(mods.creativeAndMood)
        XCTAssertTrue(mods.cropAndTransform)
        XCTAssertFalse(mods.dodgeAndBurn)

        // Selective Copy/Paste onto dark.jpg
        state.copyAdjustments()
        state.selectedPhotoIDs = [dark.id]
        state.pasteAdjustments(toSelectedInCatalog: true)

        let pastedDark = await waitUntil {
            let (dp, _, _) = await cat.loadEdits(photoID: dark.id)
            return abs(dp.temperature - 24) < 0.01 && dp.lut_builtin_id == 2
        }
        XCTAssertTrue(pastedDark, "Selective paste did not update dark.jpg")

        let (darkAfterPaste, _, _) = await cat.loadEdits(photoID: dark.id)
        XCTAssertEqual(darkAfterPaste.crop_x, 0.12, accuracy: 0.001, "Default paste must preserve target crop")
        XCTAssertEqual(darkAfterPaste.dodge_burn_count, 1, "Default paste must preserve target Dodge & Burn")

        // Batch Sync + Match Total Exposure across current view
        state.syncAdjustments(target: .currentView, mask: .defaultPaste, matchExposure: true)
        let syncStarted = await waitUntil(timeout: 2.0) { state.isSyncingEdits }
        _ = syncStarted
        let syncDone = await waitUntil(timeout: 10.0) { !state.isSyncingEdits }
        XCTAssertTrue(syncDone, "syncAdjustments timed out")
        try? await Task.sleep(for: .milliseconds(150))

        let (darkSynced, _, _) = await cat.loadEdits(photoID: dark.id)
        let (brightSynced, _, _) = await cat.loadEdits(photoID: bright.id)
        XCTAssertGreaterThan(darkSynced.exposure, state.editParams.exposure + 0.3, "Dark frame should get positive EV match")
        XCTAssertLessThan(brightSynced.exposure, state.editParams.exposure - 0.3, "Bright frame should get negative EV match")
        XCTAssertEqual(darkSynced.crop_x, 0.12, accuracy: 0.001)
        XCTAssertEqual(brightSynced.crop_x, 0.12, accuracy: 0.001)
        XCTAssertEqual(darkSynced.dodge_burn_count, 1)
        XCTAssertEqual(brightSynced.dodge_burn_count, 1)
    }

    // MARK: - 4. Zoom/Pan Clamp, Compare Mode & Focus Mask

    @MainActor
    func testE2EZoomPanClampCompareModeAndFocusMask() async throws {
        let (state, cat, _, _) = makeIsolatedAppState()
        let u1 = tempDir.appendingPathComponent("cmp_1.jpg")
        let u2 = tempDir.appendingPathComponent("cmp_2.jpg")
        let u3 = tempDir.appendingPathComponent("cmp_3.jpg")
        try writeSyntheticImage(to: u1, width: 256, height: 192, brightness: 0.5)
        try writeSyntheticImage(to: u2, width: 256, height: 192, checkerboard: true)
        try writeSyntheticImage(to: u3, width: 256, height: 192, gradient: true)

        _ = await importURLs([u1, u2, u3], into: cat)
        await state.refreshCatalog()
        state.selectPhoto(state.photos[0], openIn: .edit)

        let ready = await waitUntil { state.renderedImage != nil }
        XCTAssertTrue(ready)

        // Cursor-anchored zoom & pan clamping
        let canvas = CGSize(width: 800, height: 600)
        let fit = CGSize(width: 744, height: 496)
        state.setZoom(3.0, anchor: CGPoint(x: 400, y: 300), canvasSize: canvas, fitSize: fit)
        XCTAssertEqual(state.zoomScale, 3.0, accuracy: 0.001)

        state.setZoom(99.0, canvasSize: canvas, fitSize: fit)
        XCTAssertEqual(state.zoomScale, CanvasViewport.maxScale, accuracy: 0.001)

        let overX = max(0, (fit.width * CanvasViewport.maxScale - canvas.width) / 2.0)
        let overY = max(0, (fit.height * CanvasViewport.maxScale - canvas.height) / 2.0)
        let expectedMaxX = overX > 0 ? overX + min(24.0, overX * 0.25) : 0
        let expectedMaxY = overY > 0 ? overY + min(24.0, overY * 0.25) : 0
        state.panBy(dx: 10000, dy: -10000, canvasSize: canvas, fitSize: fit)
        XCTAssertEqual(state.zoomOffset.width, expectedMaxX, accuracy: 0.5)
        XCTAssertEqual(state.zoomOffset.height, -expectedMaxY, accuracy: 0.5)

        // Verify one-click Face Zoom centers tightly on a small detected face
        state.viewport.zoomToNormalizedRect(
            CGRect(x: 0.45, y: 0.20, width: 0.05, height: 0.06),
            fillFraction: 0.48,
            canvasSize: canvas,
            fitSize: fit
        )
        XCTAssertGreaterThanOrEqual(state.zoomScale, 4.0)
        XCTAssertLessThanOrEqual(state.zoomScale, CanvasViewport.maxScale)

        // Verify continuous pan clamp (zero 24pt jump when crossing canvasWidth)
        let edgeScale = (canvas.width + 2.0) / fit.width
        let edgeClamped = state.clampPanOffset(CGSize(width: 500, height: 0), scale: edgeScale, canvasSize: canvas, fitSize: fit)
        XCTAssertLessThan(edgeClamped.width, 2.0, "Pan clamp must not jump discontinuously by 24pt at canvas boundary")

        state.resetZoom()
        XCTAssertEqual(state.zoomScale, 1.0, accuracy: 0.001)
        XCTAssertEqual(state.zoomOffset, .zero)

        // Enter Compare Mode
        state.toggleCompareMode()
        XCTAssertTrue(state.isCompareMode)
        XCTAssertNotNil(state.compareCandidateID)
        XCTAssertNotEqual(state.compareCandidateID, state.activePhotoID)

        let candReady = await waitUntil { state.compareCandidateImage != nil }
        XCTAssertTrue(candReady, "Compare candidate image failed to render")

        let leftBefore = state.activePhotoID
        let rightBefore = state.compareCandidateID
        state.swapComparePhotos()
        XCTAssertEqual(state.activePhotoID, rightBefore)
        XCTAssertEqual(state.compareCandidateID, leftBefore)
        XCTAssertTrue(state.isCompareMode)

        state.stepCompareCandidate(delta: 1)
        XCTAssertNotNil(state.compareCandidateID)

        // Toggle Focus Mask + Clipping Overlay while comparing
        state.showFocusMask = true
        state.showClippingOverlay = true
        let reRendered = await waitUntil { state.renderedImage != nil && state.compareCandidateImage != nil }
        XCTAssertTrue(reRendered)

        // Exit Compare Mode
        state.toggleCompareMode()
        XCTAssertFalse(state.isCompareMode)
    }

    // MARK: - 5. Preset Workflow & .pcpreset File Round-Trip

    @MainActor
    func testE2EPresetWorkflowAndFileRoundTrip() async throws {
        let (state, cat, _, _) = makeIsolatedAppState()
        await state.refreshPresets()
        XCTAssertGreaterThanOrEqual(state.presets.count, 22)

        let imgURL = tempDir.appendingPathComponent("preset_test.jpg")
        try writeSyntheticImage(to: imgURL, width: 256, height: 192, gradient: true)
        _ = await importURLs([imgURL], into: cat)
        await state.refreshCatalog()
        state.selectPhoto(state.photos[0], openIn: .edit)
        let loaded = await waitUntil { state.renderedImage != nil }
        XCTAssertTrue(loaded)

        // Set custom crop before applying preset (must survive preset application)
        state.updateParams({ p in
            p.crop_x = 0.1
            p.crop_w = 0.8
            p.enabled_tools |= UInt32(PC_TOOL_CROP)
        }, commit: true)

        let builtIn = try XCTUnwrap(state.presets.first { !$0.params.isIdentity })
        state.applyPreset(builtIn, amount: 0.75)
        XCTAssertEqual(state.activePresetID, builtIn.id)
        XCTAssertEqual(state.presetAmount, 0.75, accuracy: 0.001)
        XCTAssertEqual(state.editParams.crop_x, 0.1, accuracy: 0.001)

        state.setPresetAmount(0.5, commit: true)
        XCTAssertEqual(state.presetAmount, 0.5, accuracy: 0.001)

        // Up/Down filter cycling: Original -> first -> second -> first -> Original
        let ordered = state.orderedPresetsForCycling
        XCTAssertGreaterThanOrEqual(ordered.count, 2)
        state.activePresetID = 0
        state.navigatePreset(delta: 1)
        XCTAssertEqual(state.activePresetID, ordered[0].id)
        state.navigatePreset(delta: 1)
        XCTAssertEqual(state.activePresetID, ordered[1].id)
        state.navigatePreset(delta: -1)
        XCTAssertEqual(state.activePresetID, ordered[0].id)
        state.navigatePreset(delta: -1)
        XCTAssertEqual(state.activePresetID, 0)

        // Save custom preset
        state.saveCustomPreset(name: "SysTest Look", category: "User", tags: "test", description: "System test preset")
        let saved = await waitUntil { state.presets.contains { $0.name == "SysTest Look" } }
        XCTAssertTrue(saved, "Custom preset did not appear in list")
        let custom = try XCTUnwrap(state.presets.first { $0.name == "SysTest Look" })

        // Export to .pcpreset and re-import round-trip
        var rec = pc_preset_record_t()
        copyCString(custom.name, into: &rec.name)
        copyCString(custom.category, into: &rec.category)
        copyCString(custom.tags, into: &rec.tags)
        copyCString(custom.description, into: &rec.description)
        rec.params = custom.params

        let fileURL = tempDir.appendingPathComponent("systest_look.pcpreset")
        XCTAssertEqual(fileURL.path.withCString { pc_preset_export_file(&rec, $0) }, PC_OK)

        var imported = pc_preset_record_t()
        XCTAssertEqual(fileURL.path.withCString { pc_preset_import_file($0, &imported) }, PC_OK)
        XCTAssertEqual(readCString(imported.name), "SysTest Look")
        XCTAssertEqual(imported.params.crop_x, custom.params.crop_x, accuracy: 0.001)
        XCTAssertEqual(imported.params.exposure, custom.params.exposure, accuracy: 0.001)
    }

    // MARK: - 6. Batch Export Presets Across All Formats & Scopes

    @MainActor
    func testE2EBatchExportPresetsAllFormatsAndScopes() async throws {
        let (state, cat, _, _) = makeIsolatedAppState()
        var urls: [URL] = []
        for i in 1...3 {
            let u = tempDir.appendingPathComponent("exp_\(i).jpg")
            try writeSyntheticImage(to: u, width: 400, height: 300, brightness: 0.25 + Float(i) * 0.18, gradient: true)
            urls.append(u)
        }
        let ids = await importURLs(urls, into: cat)
        XCTAssertEqual(ids.count, 3)

        // Pick 2 out of 3 and apply edits
        for id in ids.prefix(2) {
            cat.setFlag(photoID: id, flag: 1)
            var p = pc_edit_params_t.makeDefault()
            p.exposure = 0.35
            p.contrast = 15
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            cat.saveEdits(photoID: id, params: p, presetID: 0, presetAmount: 1.0)
        }
        await state.refreshCatalog()
        state.selectPhoto(state.photos[0], openIn: .catalog)

        let outDir = tempDir.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        for preset in ExportPreset.builtIns {
            var settings = ExportSettings()
            settings.apply(preset)
            settings.destinationFolder = outDir
            settings.openInFinder = false

            state.performExport(settings: settings, scope: .picks)
            let done = await waitUntil(timeout: 15.0) { !state.isExporting }
            XCTAssertTrue(done, "Export timed out for preset \(preset.name)")

            let allFiles = try FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: [.fileSizeKey])
            let matching = allFiles.filter {
                $0.lastPathComponent.hasSuffix("\(preset.suffix).\(settings.fileExtension)")
            }
            XCTAssertEqual(matching.count, 2, "Expected 2 exported files for preset \(preset.name), found \(matching.count)")
            for f in matching {
                let sz = (try f.resourceValues(forKeys: Set<URLResourceKey>([.fileSizeKey])).fileSize) ?? 0
                XCTAssertGreaterThan(sz, 500, "Exported file too small: \(f.lastPathComponent)")
                let decoded = ManagedImage.load(path: f.path, maxDim: 0, halfSizeRaw: false)
                XCTAssertNotNil(decoded, "Could not re-decode \(f.lastPathComponent)")
            }
        }

        // Verify .active scope with resize long edge = 200px
        var resizeSettings = ExportSettings()
        resizeSettings.format = Int32(PC_EXPORT_JPEG)
        resizeSettings.resizeMode = Int32(PC_RESIZE_LONG_EDGE)
        resizeSettings.resizeValue = 200
        resizeSettings.suffix = "_thumb200"
        resizeSettings.destinationFolder = outDir
        resizeSettings.openInFinder = false

        state.performExport(settings: resizeSettings, scope: .active)
        let activeDone = await waitUntil(timeout: 10.0) { !state.isExporting }
        XCTAssertTrue(activeDone)

        let files = try FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
        let resizedFile = try XCTUnwrap(files.first { $0.lastPathComponent.hasSuffix("_thumb200.jpg") })
        let resizedImg = try XCTUnwrap(ManagedImage.load(path: resizedFile.path, maxDim: 0, halfSizeRaw: false))
        XCTAssertEqual(max(resizedImg.width, resizedImg.height), 200)
    }

    // MARK: - 7. Real RAW (.ARW) Full Pipeline + GeoCLIP + Export

    @MainActor
    func testE2ERealRAWFullPipelineAndGeoCLIP() async throws {
        let rawPath = "/Users/dp/Desktop/snow/raw/11561221/PRO06000.ARW"
        guard FileManager.default.fileExists(atPath: rawPath) else {
            throw XCTSkip("Sample Sony ARW not available at \(rawPath)")
        }

        let (state, cat, _, _) = makeIsolatedAppState()
        let ids = await importURLs([URL(fileURLWithPath: rawPath)], into: cat)
        let photoID = try XCTUnwrap(ids.first)
        await state.refreshCatalog()

        let item = try XCTUnwrap(state.photos.first)
        XCTAssertTrue(item.isRaw)
        XCTAssertEqual(item.formatName, "ARW")
        XCTAssertGreaterThan(item.width, 0)
        XCTAssertGreaterThan(item.height, 0)

        state.selectPhoto(item, openIn: .edit)
        let loaded = await waitUntil(timeout: 10.0) { state.renderedImage != nil && state.paletteSwatches.count == 5 }
        XCTAssertTrue(loaded, "Real RAW preview or palette failed to load")

        state.applyAutoWhiteBalance()
        let renderedAfterWB = await waitUntil(timeout: 5.0) { state.renderedImage != nil }
        XCTAssertTrue(renderedAfterWB)

        if AIEngine.initializeIfNeeded() && AIEngine.hasGeoCLIP,
           let thumbImg = ManagedImage.loadFastPreview(path: rawPath, maxDim: 512),
           let geo = AIEngine.geolocate(image: thumbImg) {
            XCTAssertTrue(geo.lat.isFinite && geo.lon.isFinite)
            XCTAssertGreaterThan(geo.confidence, 0)
            await cat.setPhotoLocation(
                photoID: photoID,
                lat: geo.lat,
                lon: geo.lon,
                geoSource: 2,
                confidence: geo.confidence,
                country: "USA",
                city: "Tahoe",
                label: "Tahoe, USA"
            )
            let (locs, trips) = await cat.fetchLocationsAndTrips()
            XCTAssertEqual(locs.count, 1)
            XCTAssertEqual(trips.count, 1)
        }

        let outDir = tempDir.appendingPathComponent("raw_export", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        var settings = ExportSettings()
        settings.format = Int32(PC_EXPORT_JPEG)
        settings.resizeMode = Int32(PC_RESIZE_LONG_EDGE)
        settings.resizeValue = 1024
        settings.suffix = "_rawout"
        settings.destinationFolder = outDir
        settings.openInFinder = false

        state.performExport(settings: settings, scope: .active)
        let expDone = await waitUntil(timeout: 25.0) { !state.isExporting }
        XCTAssertTrue(expDone, "RAW export timed out")

        let exported = try FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(exported.count, 1)
        let decoded = try XCTUnwrap(ManagedImage.load(path: exported[0].path, maxDim: 0, halfSizeRaw: false))
        XCTAssertEqual(max(decoded.width, decoded.height), 1024)
    }

    // MARK: - 8. Resilience, Corrupt Inputs & Multi-Threaded Stress

    func testE2EResilienceCorruptInputsAndConcurrentPipelineStress() throws {
        // Missing file
        XCTAssertNil(ManagedImage.load(path: "/nonexistent/photocat_missing.arw", maxDim: 0, halfSizeRaw: true))
        XCTAssertNil(CatalogBridge.prepareImport(path: "/nonexistent/photocat_missing.arw", thumbDir: tempDir.path))

        // Corrupt 0-byte JPEG, garbage ARW, garbage .cube
        let emptyJPG = tempDir.appendingPathComponent("empty.jpg")
        try Data().write(to: emptyJPG)
        XCTAssertNil(ManagedImage.load(path: emptyJPG.path, maxDim: 0, halfSizeRaw: false))

        let garbageARW = tempDir.appendingPathComponent("garbage.arw")
        try Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04]).write(to: garbageARW)
        XCTAssertNil(ManagedImage.load(path: garbageARW.path, maxDim: 0, halfSizeRaw: true))

        let garbageCube = tempDir.appendingPathComponent("bad.cube")
        try Data("NOT A CUBE FILE\nFOO BAR\n".utf8).write(to: garbageCube)
        var lutPtr: OpaquePointer?
        XCTAssertNotEqual(garbageCube.path.withCString { pc_lut_load_cube($0, &lutPtr) }, PC_OK)
        XCTAssertNil(lutPtr)

        // Extreme edit parameters must produce finite output with zero NaN/Inf
        var srcPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(128, 96, &srcPtr), PC_OK)
        guard let src = srcPtr else { return XCTFail() }
        defer { pc_image_free(src) }
        for i in 0..<(128 * 96) {
            src.pointee.pixels[i * 4 + 0] = 0.5
            src.pointee.pixels[i * 4 + 1] = 0.4
            src.pointee.pixels[i * 4 + 2] = 0.3
            src.pointee.pixels[i * 4 + 3] = 1.0
        }

        var extreme = pc_edit_params_t.makeDefault()
        extreme.exposure = 999
        extreme.contrast = -999
        extreme.crop_w = 0
        extreme.sun_amount = 500
        extreme.enabled_tools = ~UInt32(0)

        var outPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(src, &extreme, 1, &outPtr), PC_OK)
        guard let out = outPtr else { return XCTFail() }
        defer { pc_image_free(out) }

        let totalFloats = Int(out.pointee.width) * Int(out.pointee.height) * 4
        for i in 0..<totalFloats {
            XCTAssertTrue(out.pointee.pixels[i].isFinite, "Non-finite pixel at index \(i): \(out.pointee.pixels[i])")
        }

        // Concurrent 8-way stress test (10 active tools + histogram + clipping + focus mask)
        let stressURL = tempDir.appendingPathComponent("stress.jpg")
        try writeSyntheticImage(to: stressURL, width: 256, height: 192, gradient: true)
        guard let shared = ManagedImage.load(path: stressURL.path, maxDim: 0, halfSizeRaw: false) else {
            return XCTFail("Failed to load stress image")
        }

        var heavy = pc_edit_params_t.makeDefault()
        heavy.exposure = 0.25
        heavy.contrast = 20
        heavy.highlights = -25
        heavy.shadows = 30
        heavy.structure_amount = 25
        heavy.details_small = 20
        heavy.vibrance = 18
        heavy.dehaze = 20
        heavy.glow_amount = 15
        heavy.vignette_amount = -20
        heavy.enabled_tools |= UInt32(
            PC_TOOL_DEVELOP | PC_TOOL_STRUCTURE | PC_TOOL_DETAILS |
            PC_TOOL_COLOR | PC_TOOL_LANDSCAPE | PC_TOOL_GLOW | PC_TOOL_VIGNETTE
        )

        let group = DispatchGroup()
        let lock = NSLock()
        var okCount = 0
        var dims: Set<String> = []

        for _ in 0..<8 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                if let proc = shared.process(params: heavy, applyCrop: true),
                   let cg = proc.toCGImage(showClipping: true, showFocusMask: true) {
                    _ = proc.computeHistogram()
                    lock.lock()
                    okCount += 1
                    dims.insert("\(cg.width)x\(cg.height)")
                    lock.unlock()
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20.0), .success)
        XCTAssertEqual(okCount, 8)
        XCTAssertEqual(dims.count, 1)
    }

    // MARK: - 9. App Bundle Integrity & Dynamic Library Resolution

    func testE2EAppBundleIntegrityAndDylibResolution() throws {
        let appURL = URL(fileURLWithPath: "/Users/dp/Documents/photocat/build/PhotoCat.app")
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw XCTSkip("App bundle not built at \(appURL.path)")
        }

        let fm = FileManager.default
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        let exe = appURL.appendingPathComponent("Contents/MacOS/PhotoCatApp")
        XCTAssertTrue(fm.fileExists(atPath: plist.path), "Missing Info.plist")
        XCTAssertTrue(fm.isExecutableFile(atPath: exe.path), "PhotoCatApp binary missing or not executable")

        let modelsDir = appURL.appendingPathComponent("Contents/Resources/Models")
        let requiredModels = [
            "adaptive_photo_mobile_int8_qdq.onnx",
            "image_adaptive_3dlut_classifier_srgb.onnx",
            "image_adaptive_3dlut_luts_srgb.bin",
            "geoclip/clip_vision_unnorm_fp16.onnx",
            "geoclip/head.onnx",
            "geoclip/config.json"
        ]
        for rel in requiredModels {
            let p = modelsDir.appendingPathComponent(rel).path
            XCTAssertTrue(fm.fileExists(atPath: p), "Missing bundled model: \(rel)")
        }

        // Verify all non-system dynamic libraries resolve on disk
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        proc.arguments = ["-L", exe.path]
        proc.standardOutput = pipe
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let rpathDirs = [
            "/opt/homebrew/opt/webp/lib",
            "/opt/homebrew/opt/onnxruntime/lib",
            "/opt/homebrew/lib"
        ]
        for line in output.split(separator: "\n").dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let pathPart = trimmed.split(separator: " ").first.map(String.init) else { continue }
            if pathPart.hasPrefix("/System/") || pathPart.hasPrefix("/usr/lib/") { continue }
            if pathPart.hasPrefix("@rpath/") {
                let leaf = String(pathPart.dropFirst("@rpath/".count))
                let found = rpathDirs.contains { fm.fileExists(atPath: "\($0)/\(leaf)") }
                XCTAssertTrue(found, "Unresolved @rpath dylib: \(pathPart)")
            } else {
                XCTAssertTrue(fm.fileExists(atPath: pathPart), "Missing linked dylib: \(pathPart)")
            }
        }
    }

    // MARK: - 10. Trackpad Swipe & Real NSEvent Extraction Safety

    @MainActor
    func testE2ETrackpadSwipeAndScrollEventSafety() throws {
        // Real AppKit scrollWheel NSEvent must NEVER throw NSInternalInconsistencyException
        let cgScroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -80, wheel3: 0))
        let scrollEvent = try XCTUnwrap(NSEvent(cgEvent: cgScroll))
        let extracted = CanvasMultitouchBridge.extractPayload(from: scrollEvent)
        XCTAssertEqual(extracted.type, .scrollWheel)
        XCTAssertEqual(extracted.scrollDX, -80, accuracy: 0.5)

        // Drive coordinator through two-finger swipes, momentum, three-finger swipe, and zoomed pan
        let coord = CanvasMultitouchBridge.Coordinator()
        coord.isEnabled = true
        coord.hasImage = true
        coord.isZoomed = false
        coord.canSwipePhotos = true
        coord.canSwipePresets = true
        coord.canNavigatePrev = true
        coord.canNavigateNext = true

        var navDeltas: [Int] = []
        var verticalDeltas: [Int] = []
        var panEvents: [(CGFloat, CGFloat)] = []
        coord.onSwipeNavigate = { navDeltas.append($0) }
        coord.onVerticalSwipeNavigate = { verticalDeltas.append($0) }
        coord.onPanBy = { dx, dy in panEvents.append((dx, dy)) }

        func scrollPayload(dx: CGFloat, dy: CGFloat = 0, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = []) -> CanvasMultitouchPayload {
            CanvasMultitouchPayload(
                type: .scrollWheel,
                windowID: nil,
                locationInWindow: CGPoint(x: 200, y: 200),
                scrollDX: dx,
                scrollDY: dy,
                hasPreciseScrollingDeltas: true,
                phaseRaw: phase.rawValue,
                momentumRaw: momentum.rawValue,
                timestamp: 1.0
            )
        }

        // 1. Two-finger horizontal swipe left + trailing inertial momentum -> exactly one +1
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: -20, phase: .began), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: -45, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, phase: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: -60, momentum: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        _ = coord.handlePayload(scrollPayload(dx: 0, momentum: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600)
        XCTAssertEqual(navDeltas, [1], "Swipe left should navigate forward exactly once (momentum ignored)")

        // 2. Two-finger quick flick right -> exactly one -1
        navDeltas.removeAll()
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 15, phase: .began), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 15, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, phase: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(navDeltas, [-1], "Quick flick right should navigate backward on .ended")

        // 3. Three-finger native .swipe events (deltaX == 1 left/next, -1 right/prev)
        navDeltas.removeAll()
        var swipeLeft = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeLeft.swipeDeltaX = 1
        var swipeRight = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeRight.swipeDeltaX = -1
        XCTAssertTrue(coord.handlePayload(swipeLeft, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(swipeRight, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(navDeltas, [1, -1])

        // 4. Zoomed pan should invoke onPanBy and NOT swipe photos
        navDeltas.removeAll()
        coord.isZoomed = true
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 12, dy: -8, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(navDeltas.isEmpty)
        XCTAssertEqual(panEvents.count, 1)
        XCTAssertEqual(panEvents[0].0, 12, accuracy: 0.01)
        XCTAssertEqual(panEvents[0].1, -8, accuracy: 0.01)

        // 5. Symmetric exponential pinch-zoom: +0.3 followed by -0.3 must return to exact 1.0
        var pinchScale: CGFloat = 1.0
        var pinchFlags: [Bool] = []
        coord.onZoomBy = { factor, _, isPinch in
            pinchScale *= factor
            pinchFlags.append(isPinch)
        }
        var magIn = CanvasMultitouchPayload(type: .magnify, windowID: nil, locationInWindow: .zero)
        magIn.magnification = 0.3
        var magOut = CanvasMultitouchPayload(type: .magnify, windowID: nil, locationInWindow: .zero)
        magOut.magnification = -0.3
        XCTAssertTrue(coord.handlePayload(magIn, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(magOut, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(pinchScale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(pinchFlags, [true, true])

        // 6. Vertical two-finger swipe up + trailing momentum -> exactly one +1 filter step
        coord.isZoomed = false
        navDeltas.removeAll()
        verticalDeltas.removeAll()
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: -20, phase: .began), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: -45, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: 0, phase: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: -60, momentum: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        _ = coord.handlePayload(scrollPayload(dx: 0, dy: 0, momentum: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600)
        XCTAssertTrue(navDeltas.isEmpty)
        XCTAssertEqual(verticalDeltas, [1], "Vertical swipe up should step next filter once (momentum ignored)")

        // 7. Vertical quick flick down -> exactly one -1 filter step
        verticalDeltas.removeAll()
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: 15, phase: .began), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: 15, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: 0, phase: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(verticalDeltas, [-1], "Vertical flick down should step previous filter on .ended")

        // 8. Three-finger native vertical .swipe events (deltaY == 1 up/next, -1 down/prev)
        verticalDeltas.removeAll()
        var swipeUp = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeUp.swipeDeltaY = 1
        var swipeDown = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeDown.swipeDeltaY = -1
        XCTAssertTrue(coord.handlePayload(swipeUp, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(swipeDown, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(verticalDeltas, [1, -1])
    }

    // MARK: - 11. Portrait RAW Orientation & Upright Sky Verification

    @MainActor
    func testE2EPortraitRAWStaysPortraitAndUpright() async throws {
        let rawPath = "/Users/dp/Desktop/snow/raw/11561221/PRO06025.ARW"
        guard FileManager.default.fileExists(atPath: rawPath) else {
            throw XCTSkip("Sample portrait Sony ARW not available at \(rawPath)")
        }

        func topBottomBlueAvg(_ img: ManagedImage) -> (top: Float, bot: Float) {
            let w = img.width
            let h = img.height
            let rows = max(1, h / 10)
            let p = img.ptr.pointee.pixels!
            var topSum: Double = 0
            var botSum: Double = 0
            for y in 0..<rows {
                for x in 0..<w {
                    topSum += Double(p[(y * w + x) * 4 + 2])
                    botSum += Double(p[((h - 1 - y) * w + x) * 4 + 2])
                }
            }
            let n = Double(rows * w)
            return (Float(topSum / n), Float(botSum / n))
        }

        // 1. Thumbnail decoder must be portrait and upright (sky at top)
        let thumb = try XCTUnwrap(ManagedImage.loadThumbnail(path: rawPath, maxDim: 480))
        XCTAssertGreaterThan(thumb.height, thumb.width, "Thumbnail must stay portrait, got \(thumb.width)x\(thumb.height)")
        let tbThumb = topBottomBlueAvg(thumb)
        XCTAssertGreaterThan(tbThumb.top, tbThumb.bot + 0.12, "Thumbnail sky should be at top: \(tbThumb)")

        // 2. Fast preview decoder must be portrait and upright (sky at top)
        let fast = try XCTUnwrap(ManagedImage.loadFastPreview(path: rawPath, maxDim: 960))
        XCTAssertGreaterThan(fast.height, fast.width, "Fast preview must stay portrait, got \(fast.width)x\(fast.height)")
        let tbFast = topBottomBlueAvg(fast)
        XCTAssertGreaterThan(tbFast.top, tbFast.bot + 0.12, "Fast preview sky should be at top: \(tbFast)")

        // 3. Full LibRaw linear demosaic must be portrait and upright (sky at top)
        let demosaic = try XCTUnwrap(ManagedImage.load(path: rawPath, maxDim: 1200, halfSizeRaw: true))
        XCTAssertGreaterThan(demosaic.height, demosaic.width, "LibRaw demosaic must stay portrait, got \(demosaic.width)x\(demosaic.height)")
        let tbFull = topBottomBlueAvg(demosaic)
        XCTAssertGreaterThan(tbFull.top, tbFull.bot + 0.05, "LibRaw demosaic sky should be at top: \(tbFull)")

        // 4. Demosaic must have no optical-black border on the right edge (inset crop applied)
        let dw = demosaic.width
        let dh = demosaic.height
        let dp = demosaic.ptr.pointee.pixels!
        let edgeCols = max(1, dw / 40)
        var rightEdgeSum: Double = 0
        for y in 0..<dh {
            for x in (dw - edgeCols)..<dw {
                let idx = (y * dw + x) * 4
                rightEdgeSum += Double(0.2126 * dp[idx] + 0.7152 * dp[idx + 1] + 0.0722 * dp[idx + 2])
            }
        }
        let rightEdgeMeanLuma = Float(rightEdgeSum / Double(dh * edgeCols))
        XCTAssertGreaterThan(rightEdgeMeanLuma, 0.10, "Optical-black border detected on right edge: mean luma \(rightEdgeMeanLuma)")

        // 5. Processed neutral RAW render must have bright camera-matched exposure (p92 > 0.60)
        var neutralParams = pc_edit_params_t()
        pc_edit_params_default(&neutralParams)
        let processed = try XCTUnwrap(demosaic.process(params: neutralParams, applyCrop: false))
        let pw = processed.width
        let ph = processed.height
        let pp = processed.ptr.pointee.pixels!
        var lumas: [Float] = []
        lumas.reserveCapacity((pw * ph) / 16)
        var y = 0
        while y < ph {
            var x = 0
            while x < pw {
                let idx = (y * pw + x) * 4
                let r: Float = pp[idx]
                let g: Float = pp[idx + 1]
                let b: Float = pp[idx + 2]
                lumas.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
                x += 4
            }
            y += 4
        }
        lumas.sort()
        let p92 = lumas[Int(Double(lumas.count - 1) * 0.92)]
        XCTAssertGreaterThan(p92, 0.60, "Processed neutral RAW exposure too dark: p92=\(p92)")
    }

    // MARK: - 12. Command-Hold Shortcut Highlight State

    @MainActor
    func testShortcutHintHoldAndCancel() async throws {
        let hints = ShortcutHintState()
        XCTAssertFalse(hints.isShowing)

        // Quick Cmd tap + keyDown must cancel pending reveal
        hints.handleFlagsChanged(commandPressed: true, delay: 0.15)
        hints.handleKeyDown()
        try? await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(hints.isShowing, "Quick Cmd shortcut tap should not flash hint badges")

        // Sustained Cmd hold reveals badges, release hides them
        hints.handleFlagsChanged(commandPressed: true, delay: 0)
        XCTAssertTrue(hints.isShowing)
        hints.handleFlagsChanged(commandPressed: false)
        XCTAssertFalse(hints.isShowing)

        // App deactivation immediately hides badges
        hints.handleFlagsChanged(commandPressed: true, delay: 0)
        XCTAssertTrue(hints.isShowing)
        hints.hideImmediately()
        XCTAssertFalse(hints.isShowing)
    }

    // MARK: - 13. Multi-Selection (All / Partial / Shift-Range) & Batch Clear Attributes

    @MainActor
    func testMultiSelectionAndBatchClearAttributes() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "sel_clear")
        let imgDir = tempDir.appendingPathComponent("sel_imgs", isDirectory: true)
        try FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)

        var urls: [URL] = []
        for i in 0..<5 {
            let u = imgDir.appendingPathComponent("p\(i).jpg")
            try writeSyntheticImage(to: u, width: 64, height: 48, brightness: 0.3 + Float(i) * 0.1, gradient: true)
            urls.append(u)
        }

        let ids = await importURLs(urls, into: cat)
        XCTAssertEqual(ids.count, 5)

        // Seed location, edits, rating, flag, favorite on all 5 photos
        for id in ids {
            await cat.setPhotoLocation(photoID: id, lat: 37.77, lon: -122.42, geoSource: 2, confidence: 0.9, country: "USA", city: "SF", label: "San Francisco")
            var ep = pc_edit_params_t.makeDefault()
            ep.exposure = 1.0
            ep.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            cat.saveEdits(photoID: id, params: ep, presetID: 0, presetAmount: 1.0)
            cat.setRating(photoID: id, rating: 4)
            cat.setFlag(photoID: id, flag: 1)
            cat.setFavorite(photoID: id, isFavorite: true)
        }
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 5)
        XCTAssertEqual(state.locations.first?.count, 5)

        let ordered = state.photos

        // Plain click -> [0], anchor=0
        state.selectPhoto(ordered[0], orderedList: ordered)
        XCTAssertEqual(state.selectedPhotoIDs, [ordered[0].id])

        // Shift-click [3] -> contiguous [0,1,2,3]
        state.selectPhoto(ordered[3], rangeSelection: true, orderedList: ordered)
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered[0...3].map(\.id)))

        // Shift-click [2] -> shrinks cleanly from anchor 0 to [0,1,2]
        state.selectPhoto(ordered[2], rangeSelection: true, orderedList: ordered)
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered[0...2].map(\.id)))

        // Cmd-click [4] -> partial toggle adds [4] -> [0,1,2,4], anchor=4
        state.selectPhoto(ordered[4], extendSelection: true, orderedList: ordered)
        XCTAssertEqual(state.selectedPhotoIDs, Set([ordered[0].id, ordered[1].id, ordered[2].id, ordered[4].id]))

        // Cmd-click [1] -> partial toggle removes [1] -> [0,2,4], anchor=1
        state.selectPhoto(ordered[1], extendSelection: true, orderedList: ordered)
        XCTAssertEqual(state.selectedPhotoIDs, Set([ordered[0].id, ordered[2].id, ordered[4].id]))

        // Select All
        state.mode = .catalog
        state.selectAllPhotos()
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered.map(\.id)))

        // Cmd+A shortcut handler: nil responder selects all photos
        state.deselectAllPhotos()
        XCTAssertTrue(state.handleSelectAllShortcut(firstResponder: nil))
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered.map(\.id)))

        // Cmd+A shortcut handler: read-only NSTextView (e.g., .textSelection(.enabled)) still selects all photos
        state.deselectAllPhotos()
        let readOnlyTV = NSTextView(frame: .zero)
        readOnlyTV.isEditable = false
        readOnlyTV.string = "EXIF label"
        XCTAssertTrue(state.handleSelectAllShortcut(firstResponder: readOnlyTV))
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered.map(\.id)))

        // Cmd+A shortcut handler: empty auto-focused editable NSTextView still selects all photos
        state.deselectAllPhotos()
        let emptyEditableTV = NSTextView(frame: .zero)
        emptyEditableTV.isEditable = true
        emptyEditableTV.string = ""
        XCTAssertTrue(state.handleSelectAllShortcut(firstResponder: emptyEditableTV))
        XCTAssertEqual(state.selectedPhotoIDs, Set(ordered.map(\.id)))

        // Cmd+A shortcut handler: non-empty editable NSTextView selects text instead of photos
        state.deselectAllPhotos()
        let editableTV = NSTextView(frame: .zero)
        editableTV.isEditable = true
        editableTV.string = "hello"
        XCTAssertTrue(state.handleSelectAllShortcut(firstResponder: editableTV))
        XCTAssertEqual(editableTV.selectedRange(), NSRange(location: 0, length: 5))
        XCTAssertTrue(state.selectedPhotoIDs.isEmpty)

        // Cmd+A shortcut handler: modal overlay blocks photo selection
        state.showExportSheet = true
        XCTAssertFalse(state.handleSelectAllShortcut(firstResponder: nil))
        XCTAssertTrue(state.selectedPhotoIDs.isEmpty)
        state.showExportSheet = false

        // Deselect All
        state.deselectAllPhotos()
        XCTAssertTrue(state.selectedPhotoIDs.isEmpty)

        // Invert Selection on [0, 3] -> [1, 2, 4]
        state.selectedPhotoIDs = [ordered[0].id, ordered[3].id]
        state.invertSelection()
        XCTAssertEqual(state.selectedPhotoIDs, Set([ordered[1].id, ordered[2].id, ordered[4].id]))

        // Batch clear location on [0, 1, 2], leave [3, 4] intact
        let locTargets = Set(ordered[0...2].map(\.id))
        await cat.clearPhotoLocations(photoIDs: locTargets)
        await state.refreshCatalog()
        XCTAssertEqual(state.locations.first?.count, 2)
        for p in state.photos {
            if locTargets.contains(p.id) {
                XCTAssertFalse(p.hasGPS)
                XCTAssertEqual(p.geoSource, 0)
                XCTAssertEqual(p.locationLabel, "")
            } else {
                XCTAssertTrue(p.hasGPS)
                XCTAssertEqual(p.locationLabel, "San Francisco")
            }
        }

        // Batch clear edits on [0, 1], leave [2, 3, 4] edited
        let editTargets = Set(ordered[0...1].map(\.id))
        await cat.clearEdits(photoIDs: editTargets)
        await state.refreshCatalog()
        for p in state.photos {
            var (loaded, _, _) = await cat.loadEdits(photoID: p.id)
            if editTargets.contains(p.id) {
                XCTAssertFalse(p.isEdited)
                XCTAssertEqual(pc_edit_params_is_identity(&loaded), 1)
            } else {
                XCTAssertTrue(p.isEdited)
                XCTAssertEqual(loaded.exposure, 1.0, accuracy: 0.001)
            }
        }
    }

    // MARK: - 14. Metal Per-Pixel Filter Wash Shader Compilation & Triggering

    @MainActor
    func testFilterWashMetalShaderCompilationAndTriggering() async throws {
        let engine = FilterWashMetalEngine.shared
        guard engine.isAvailable else {
            throw XCTSkip("No Metal GPU device available on host")
        }

        let (state, cat, _, _) = makeIsolatedAppState(subpath: "filter_wash")
        await state.refreshPresets()
        let imgURL = tempDir.appendingPathComponent("wash_test.jpg")
        try writeSyntheticImage(to: imgURL, width: 192, height: 128, gradient: true)
        _ = await importURLs([imgURL], into: cat)
        await state.refreshCatalog()

        state.selectPhoto(state.photos[0], openIn: .edit)
        let loaded = await waitUntil { state.renderedImage != nil }
        XCTAssertTrue(loaded)

        let baseCG = try XCTUnwrap(state.renderedImage)
        XCTAssertNotNil(engine.makeTexture(from: baseCG))

        // Interactive slider drags must NOT arm a filter wash transition
        state.updateParams({ $0.exposure = 0.2 }, commit: false)
        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertNil(state.activeFilterWash)

        // Applying a non-identity preset triggers a per-pixel wash transition
        let builtIn = try XCTUnwrap(state.presets.first { !$0.params.isIdentity })
        state.applyPreset(builtIn, amount: 1.0)
        let triggered = await waitUntil(timeout: 3.0) { state.activeFilterWash != nil }
        XCTAssertTrue(triggered, "Expected applyPreset to trigger activeFilterWash")

        let wash = try XCTUnwrap(state.activeFilterWash)
        XCTAssertFalse(wash.fromImage === wash.toImage)
        XCTAssertEqual(wash.fromImage.width, wash.toImage.width)
        XCTAssertEqual(wash.fromImage.height, wash.toImage.height)

        state.clearFilterWash(matching: wash.id)
        XCTAssertNil(state.activeFilterWash)
    }

    // MARK: - 15. Vision Portrait Annotations & Retouch Toggle on Real Portrait RAW

    @MainActor
    func testPortraitVisionAnnotationsOnRealPortrait() async throws {
        let portraitPath = "/Users/dp/Desktop/snow/raw/11561221/PRO06032.ARW"
        guard FileManager.default.fileExists(atPath: portraitPath) else {
            throw XCTSkip("Sample portrait ARW not available at \(portraitPath)")
        }

        let (state, cat, _, _) = makeIsolatedAppState(subpath: "portrait_adv")
        _ = await importURLs([URL(fileURLWithPath: portraitPath)], into: cat)
        await state.refreshCatalog()
        let item = try XCTUnwrap(state.photos.first)

        state.selectPhoto(item, openIn: .edit)
        let loaded = await waitUntil(timeout: 10.0) { state.portraitReport != nil }
        XCTAssertTrue(loaded, "Expected Vision PortraitAdvisor to detect face on PRO06032.ARW")

        let report = try XCTUnwrap(state.portraitReport)
        XCTAssertEqual(report.face.valid, 1)
        XCTAssertFalse(report.suggestions.isEmpty, "Expected at least one portrait suggestion")
        print("Portrait suggestions on PRO06032.ARW: \(report.suggestions.map(\.title))  spots=\(report.blemishSpots.count)")

        let first = report.suggestions[0]
        XCTAssertFalse(state.isPortraitSuggestionApplied(first))
        state.togglePortraitSuggestion(first)
        XCTAssertTrue(state.isPortraitSuggestionApplied(first))
        XCTAssertNotEqual(state.editParams.enabled_tools & UInt32(PC_TOOL_PORTRAIT), 0)

        let rendered = await waitUntil(timeout: 5.0) { state.renderedImage != nil }
        XCTAssertTrue(rendered)

        state.togglePortraitSuggestion(first)
        XCTAssertFalse(state.isPortraitSuggestionApplied(first))
    }

    // MARK: - 16. Progressive Batched Zoom Tile Detail Loading

    @MainActor
    func testZoomTileBatchedDetailLoading() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "zoom_tiles")
        let imgURL = tempDir.appendingPathComponent("hires_detail.jpg")
        try writeSyntheticImage(to: imgURL, width: 1200, height: 900, gradient: true)
        _ = await importURLs([imgURL], into: cat)
        await state.refreshCatalog()

        state.selectPhoto(state.photos[0], openIn: .edit)
        let loaded = await waitUntil { state.renderedImage != nil }
        XCTAssertTrue(loaded)

        // At Fit (1.0x), no high-res ROI should be allocated
        XCTAssertNil(state.zoomTiles.activeROI)

        // Zoom to 3.0x and request viewport ROI
        state.zoomTiles.updateViewport(
            scale: 3.0,
            offset: .zero,
            canvasSize: CGSize(width: 900, height: 675),
            fitSize: CGSize(width: 800, height: 600),
            proxyRendered: state.renderedProxyImage,
            params: state.editParams,
            applyCrop: true,
            showClipping: false,
            showFocusMask: false
        )

        let ready = await waitUntil(timeout: 5.0) { state.zoomTiles.isFullDetailReady }
        XCTAssertTrue(ready, "Expected fast zoom ROI to finish loading")
        let roi = try XCTUnwrap(state.zoomTiles.activeROI)
        XCTAssertGreaterThan(roi.image.width, 0)
        XCTAssertGreaterThan(roi.image.height, 0)
        XCTAssertEqual(roi.scale, 3.0, accuracy: 0.01)
        XCTAssertLessThan(roi.rect.width, 1.0, "Zoomed ROI should cover only a sub-region of the image")

        // Zooming back to Fit clears ROI cache
        state.zoomTiles.updateViewport(
            scale: 1.0,
            offset: .zero,
            canvasSize: CGSize(width: 900, height: 675),
            fitSize: CGSize(width: 800, height: 600),
            proxyRendered: state.renderedProxyImage,
            params: state.editParams,
            applyCrop: true,
            showClipping: false,
            showFocusMask: false
        )
        XCTAssertNil(state.zoomTiles.activeROI)
        XCTAssertFalse(state.zoomTiles.isFullDetailReady)

        // Verify native screen-space CALayer frame calculation at 1.0x and 8.0x
        let sampleNorm = CGRect(x: 0.1, y: 0.15, width: 0.5, height: 0.30)
        let sampleFit = CGSize(width: 400, height: 600)
        let sampleCanvas = CGSize(width: 400, height: 600)
        let nonFlipped1x = ZoomTileLayerView.layerFrame(
            for: sampleNorm, fitSize: sampleFit, canvasSize: sampleCanvas, scale: 1.0, offset: .zero, isGeometryFlipped: false
        )
        XCTAssertEqual(nonFlipped1x.origin.x, 40, accuracy: 0.01)
        XCTAssertEqual(nonFlipped1x.origin.y, 330, accuracy: 0.01)
        XCTAssertEqual(nonFlipped1x.width, 200, accuracy: 0.01)
        XCTAssertEqual(nonFlipped1x.height, 180, accuracy: 0.01)
        let flipped1x = ZoomTileLayerView.layerFrame(
            for: sampleNorm, fitSize: sampleFit, canvasSize: sampleCanvas, scale: 1.0, offset: .zero, isGeometryFlipped: true
        )
        XCTAssertEqual(flipped1x.origin.y, 90, accuracy: 0.01)
        let zoomed8x = ZoomTileLayerView.layerFrame(
            for: sampleNorm, fitSize: sampleFit, canvasSize: sampleCanvas, scale: 8.0, offset: CGSize(width: 50, height: -20), isGeometryFlipped: true
        )
        XCTAssertEqual(zoomed8x.width, 1600, accuracy: 0.01)
        XCTAssertEqual(zoomed8x.height, 1440, accuracy: 0.01)
        let expectedX: CGFloat = -1030.0
        let expectedY: CGFloat = -1400.0
        XCTAssertEqual(zoomed8x.origin.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(zoomed8x.origin.y, expectedY, accuracy: 0.01)
    }

    // MARK: - 17. Local VLM AI Director Parsing & C11 Self-Critique

    @MainActor
    func testVLMRetouchPlanParsingAndSelfCritique() async throws {
        let fenced = """
        Here is my recommendation:
        ```json
        {
          "scene": "Snow Mountain Portrait",
          "diagnosis": "Highlights on snow are near clipping; skin is slightly cool.",
          "plan": "Pull highlights, add gentle warmth, lift shadows on subject.",
          "base_model": "rsfnet_ppr10k_a",
          "base_amount": 135,
          "adjustments": {
            "exposure": 2.4,
            "highlights": -95,
            "shadows": 30,
            "temperature": 18,
            "saturation": 6,
            "portrait_blemishes": true,
            "portrait_skin_smooth": 25
          }
        }
        ```
        """
        let plan = try XCTUnwrap(VLMRetouchPlan.parse(from: fenced))
        XCTAssertEqual(plan.scene, "Snow Mountain Portrait")
        XCTAssertEqual(plan.baseModelStyle, .ppr10kA)
        XCTAssertEqual(plan.base_amount, 100, accuracy: 0.001)
        XCTAssertEqual(plan.adjustments.exposure, 1.5, accuracy: 0.001)
        XCTAssertEqual(plan.adjustments.highlights, -80, accuracy: 0.001)
        XCTAssertTrue(plan.adjustments.portrait_blemishes)

        // Verify C11 self-critique pulls back highlights when a deliberately overexposed plan clips
        let imgURL = tempDir.appendingPathComponent("bright_snow.jpg")
        try writeSyntheticImage(to: imgURL, width: 160, height: 120, brightness: 0.78, gradient: true)
        let evalImg = try XCTUnwrap(ManagedImage.load(path: imgURL.path, maxDim: 512, halfSizeRaw: true))

        let aggressivePlan = VLMRetouchPlan(
            scene: "Snow Test",
            diagnosis: "Test overexposure",
            plan: "Should trigger highlight guard",
            base_model: "none",
            base_amount: 0,
            adjustments: VLMRetouchAdjustments(exposure: 1.5, contrast: 20, highlights: 40)
        )
        let (refined, notes) = VLMRetouchApplier.buildAndCritiqueParams(
            plan: aggressivePlan,
            baseParams: .makeDefault(),
            workingImage: evalImg,
            presetImage: evalImg,
            portraitReport: nil
        )
        XCTAssertTrue(notes.contains("Protected highlights"), "Expected self-critique to protect highlights, got: \(notes)")
        XCTAssertLessThan(refined.exposure, 1.5)
        XCTAssertLessThan(refined.highlights, 40)
    }

    // MARK: - 18. Non-Destructive Hover Preview (Presets & AI Retouch)

    @MainActor
    func testHoverPreviewNonDestructiveAndRestoresOnExit() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "hover_preview")
        let imgURL = tempDir.appendingPathComponent("hover_sample.jpg")
        try writeSyntheticImage(to: imgURL, width: 320, height: 240, brightness: 0.45, gradient: true)
        _ = await importURLs([imgURL], into: cat)
        await state.refreshCatalog()
        let presets = await cat.fetchPresets()
        state.presets = presets
        XCTAssertGreaterThanOrEqual(presets.count, 2)

        state.selectPhoto(state.photos[0], openIn: .edit)
        let loaded = await waitUntil { state.renderedImage != nil }
        XCTAssertTrue(loaded)

        // 1. Hover preset 0 -> live preview appears without mutating edits or undo history
        let p0 = presets[0]
        let p1 = presets[1]
        state.beginHoverPreview(preset: p0)
        let gotP0 = await waitUntil(timeout: 3.0) { state.hoverPreviewImage != nil }
        XCTAssertTrue(gotP0, "Expected hoverPreviewImage for preset 0")
        XCTAssertTrue(state.editParams.isIdentity)
        XCTAssertEqual(state.activePresetID, 0)
        XCTAssertFalse(state.canUndo)
        XCTAssertEqual(state.hoverPreviewKey, "preset:\(p0.id)")

        // 2. Switch hover to preset 1, then send stale exit for preset 0 -> race guard keeps preset 1
        state.beginHoverPreview(preset: p1)
        state.endHoverPreview(matchingKey: "preset:\(p0.id)")
        XCTAssertEqual(state.hoverPreviewKey, "preset:\(p1.id)")

        // 3. Anti-flicker grace window: exiting p1 then immediately hovering p0 retains preview image without flash
        state.endHoverPreview(matchingKey: "preset:\(p1.id)")
        XCTAssertNotNil(state.hoverPreviewImage, "Grace window must retain previous preview during card-to-card sweep")
        state.beginHoverPreview(preset: p0)
        XCTAssertEqual(state.hoverPreviewKey, "preset:\(p0.id)")
        XCTAssertNotNil(state.hoverPreviewImage)

        // 4. Exiting p0 clears preview after the 90ms grace window
        state.endHoverPreview(matchingKey: "preset:\(p0.id)")
        let clearedAfterGrace = await waitUntil(timeout: 1.0) { state.hoverPreviewImage == nil && state.hoverPreviewKey == nil }
        XCTAssertTrue(clearedAfterGrace, "Expected hover preview to clear after grace period")

        // 5. Immediate outer-grid exit clears synchronously
        state.beginHoverPreview(preset: p0)
        XCTAssertNotNil(state.hoverPreviewImage)
        state.endHoverPreview()
        XCTAssertNil(state.hoverPreviewImage)
        XCTAssertNil(state.hoverPreviewKey)

        // 6. AI Retouch hover preview (when RSFNet model is available)
        if state.hasRSFNet, let style = state.availablePrimaryRetouchStyles.first {
            state.beginHoverPreview(rsfStyle: style)
            let gotAI = await waitUntil(timeout: 5.0) { state.hoverPreviewImage != nil }
            XCTAssertTrue(gotAI, "Expected hoverPreviewImage for AI Retouch style \(style.title)")
            XCTAssertEqual(state.editParams.rsfnet_style, 0)
            XCTAssertFalse(state.canUndo)
            state.endHoverPreview(matchingKey: "rsf:\(style.rawValue)", immediate: true)
            XCTAssertNil(state.hoverPreviewImage)
            XCTAssertNil(state.hoverPreviewKey)
        }
    }

    // MARK: - 19. AI Auto-Cataloging by Criteria & Auto Albums

    @MainActor
    func testE2EAIAutoCatalogingByCriteriaAndCustomAlbums() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "ai_catalog")
        let img1 = tempDir.appendingPathComponent("scene_a.jpg")
        let img2 = tempDir.appendingPathComponent("scene_b.jpg")
        try writeSyntheticImage(to: img1, width: 320, height: 240, brightness: 0.48, gradient: true)
        try writeSyntheticImage(to: img2, width: 320, height: 240, brightness: 0.14, gradient: false)
        _ = await importURLs([img1, img2], into: cat)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 2)
        XCTAssertEqual(state.aiSummary.analyzed, 0)

        var criteria = AICatalogCriteria()
        criteria.scope = .all
        criteria.reanalyzeExisting = true
        criteria.autoCreateAlbums = true
        criteria.detectBurstsAndDuplicates = true

        state.runAIAutoCatalog(criteria: criteria)
        let done = await waitUntil(timeout: 15.0) { !state.isOrganizingAI && state.aiSummary.analyzed == 2 }
        XCTAssertTrue(done, "Expected AI auto-cataloging to tag both photos")
        XCTAssertFalse(state.aiCategories.isEmpty)
        XCTAssertTrue(state.albums.contains(where: { $0.name.hasPrefix("AI · ") }), "Expected auto-created AI album")

        // Filtering by AI category works
        let firstCat = try XCTUnwrap(state.aiCategories.first)
        state.activeView = .aiCategory(firstCat.label)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, firstCat.count)

        // Clearing AI tags resets summary to 0
        state.activeView = .all
        await state.refreshCatalog()
        state.clearAITags(for: Set(state.photos.map(\.id)))
        let cleared = await waitUntil(timeout: 3.0) { state.aiSummary.analyzed == 0 }
        XCTAssertTrue(cleared)
    }
}
