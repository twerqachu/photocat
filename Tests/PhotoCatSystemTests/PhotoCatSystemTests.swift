import AppKit
import CoreGraphics
import CPhotoCatCore
import Foundation
import SwiftUI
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
        state.panBy(dx: 100000, dy: -100000, canvasSize: canvas, fitSize: fit)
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

        func scrollPayload(dx: CGFloat, dy: CGFloat = 0, phase: NSEvent.Phase = [], momentum: NSEvent.Phase = [], precise: Bool = true, zoomMod: Bool = false) -> CanvasMultitouchPayload {
            CanvasMultitouchPayload(
                type: .scrollWheel,
                windowID: nil,
                locationInWindow: CGPoint(x: 200, y: 200),
                scrollDX: dx,
                scrollDY: dy,
                hasPreciseScrollingDeltas: precise,
                phaseRaw: phase.rawValue,
                momentumRaw: momentum.rawValue,
                timestamp: 1.0,
                zoomMod: zoomMod
            )
        }

        // 1. Touch-scroll / wheel events over fit image must NEVER switch photos or filters
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: -20, phase: .began), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: -80, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: 0, phase: .ended), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: 0, dy: -80, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: -40, precise: false), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: 0, dy: -40, precise: false), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(navDeltas.isEmpty, "Scroll events must never switch photos")
        XCTAssertTrue(verticalDeltas.isEmpty, "Scroll events must never switch filters")

        // 2. Three-finger native .swipe events (deltaX == 1 left/next, -1 right/prev)
        navDeltas.removeAll()
        var swipeLeft = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeLeft.swipeDeltaX = 1
        var swipeRight = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeRight.swipeDeltaX = -1
        XCTAssertTrue(coord.handlePayload(swipeLeft, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(swipeRight, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(navDeltas, [1, -1])

        // 3. Zoomed pan should invoke onPanBy and NOT swipe photos
        navDeltas.removeAll()
        coord.isZoomed = true
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 12, dy: -8, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(navDeltas.isEmpty)
        XCTAssertEqual(panEvents.count, 1)
        XCTAssertEqual(panEvents[0].0, 12, accuracy: 0.01)
        XCTAssertEqual(panEvents[0].1, -8, accuracy: 0.01)

        // 4. Modifier + scroll wheel zooms image
        var modZoomFactors: [CGFloat] = []
        coord.onZoomBy = { factor, _, isPinch in
            if !isPinch { modZoomFactors.append(factor) }
        }
        XCTAssertTrue(coord.handlePayload(scrollPayload(dx: 0, dy: 20, zoomMod: true), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(modZoomFactors.count, 1)
        XCTAssertGreaterThan(modZoomFactors[0], 1.0)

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

        // 6. Three-finger native vertical .swipe events (deltaY == 1 up/next, -1 down/prev)
        coord.isZoomed = false
        verticalDeltas.removeAll()
        var swipeUp = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeUp.swipeDeltaY = 1
        var swipeDown = CanvasMultitouchPayload(type: .swipe, windowID: nil, locationInWindow: .zero)
        swipeDown.swipeDeltaY = -1
        XCTAssertTrue(coord.handlePayload(swipeUp, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertTrue(coord.handlePayload(swipeDown, localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertEqual(verticalDeltas, [1, -1])

        // 9. Disabled coordinator (e.g. hidden Edit canvas behind Catalog) must NEVER swallow scroll events
        coord.isEnabled = false
        coord.isZoomed = true
        coord.canSwipePresets = true
        coord.canSwipePhotos = true
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: 0, dy: -40, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: -40, dy: 0, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        coord.isZoomed = false
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: 0, dy: -60, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
        XCTAssertFalse(coord.handlePayload(scrollPayload(dx: -60, dy: 0, phase: .changed), localPoint: CGPoint(x: 200, y: 200), boundsHeight: 600))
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
        XCTAssertTrue(engine.isZoomResolveAvailable)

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

        // Verify screen-space PortraitAnnotationsOverlay mapping matches ZoomTileLayerView origin
        let p1x = PortraitAnnotationsOverlay.imageToScreen(
            nx: 0.1, ny: 0.15, canvasSize: sampleCanvas, fitSize: sampleFit, scale: 1.0, offset: .zero
        )
        XCTAssertEqual(p1x.x, flipped1x.origin.x, accuracy: 0.01)
        XCTAssertEqual(p1x.y, flipped1x.origin.y, accuracy: 0.01)

        let p4x = PortraitAnnotationsOverlay.imageToScreen(
            nx: 0.25, ny: 0.5, canvasSize: sampleCanvas, fitSize: sampleFit, scale: 4.0, offset: CGSize(width: -30, height: 40)
        )
        let tile4x = ZoomTileLayerView.layerFrame(
            for: CGRect(x: 0.25, y: 0.5, width: 0.1, height: 0.1),
            fitSize: sampleFit, canvasSize: sampleCanvas, scale: 4.0, offset: CGSize(width: -30, height: 40), isGeometryFlipped: true
        )
        XCTAssertEqual(p4x.x, tile4x.origin.x, accuracy: 0.01)
        XCTAssertEqual(p4x.y, tile4x.origin.y, accuracy: 0.01)

        let p8x = PortraitAnnotationsOverlay.imageToScreen(
            nx: 0.1, ny: 0.15, canvasSize: sampleCanvas, fitSize: sampleFit, scale: 8.0, offset: CGSize(width: 50, height: -20)
        )
        XCTAssertEqual(p8x.x, expectedX, accuracy: 0.01)
        XCTAssertEqual(p8x.y, expectedY, accuracy: 0.01)

        // Verify dynamic pill width is tight and monotonic for short vs long titles
        let shortW = PortraitAnnotationsOverlay.pillWidth(for: "Brighten eyes")
        let longW = PortraitAnnotationsOverlay.pillWidth(for: "Remove 14 blemishes")
        XCTAssertGreaterThanOrEqual(shortW, 88)
        XCTAssertLessThanOrEqual(longW, 190)
        XCTAssertGreaterThan(longW, shortW)
    }

    // MARK: - 16b. Default portrait retouch model

    @MainActor
    func testAutomaticStyleMatchesSceneAndUsesOpenModels() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "portrait_default")
        // Models are found only after the engine has started
        _ = AIEngine.initializeIfNeeded()
        try XCTSkipUnless(RSFNetStyle.adaintPPR10kA.isAvailable, "AdaInt model file is not installed")

        state.hasRSFNet = AIEngine.hasRSFNet  // set by the app bootstrap, which tests skip
        XCTAssertEqual(RSFNetStyle.automatic(forPeople: true), .adaintPPR10kA)
        XCTAssertEqual(RSFNetStyle.automatic(forPeople: false), .adaintFivek)
        XCTAssertFalse(RSFNetStyle.primaryCases.contains { $0.isResearchOnly })
        XCTAssertEqual(RSFNetStyle.primaryCases.first, .adaintPPR10kA)

        // Reordering must not drop or duplicate a style
        let shown = RSFNetStyle.primaryCases + RSFNetStyle.comparisonCases
        XCTAssertEqual(shown.count, Set(shown).count)
        XCTAssertEqual(Set(shown), Set(RSFNetStyle.availableCases))

        func candidates(_ category: String) -> [RSFNetStyle] {
            AIMagicEngine.candidateStyles(for: AICatalogPhotoAnalysis(
                photoID: 1, folderPath: "", dateTaken: "", category: category, tags: [],
                lighting: "Balanced", faceCount: 1, eyesClosed: false, sharpness: 0.5,
                aesthetic: 0.5, qualityBucket: "", burstGroup: 0, isBurstBest: false, featurePrint: nil
            ))
        }
        XCTAssertEqual(candidates("Portrait").first, .adaintPPR10kA)
        XCTAssertEqual(candidates("People").first, .adaintPPR10kA)
        XCTAssertFalse(candidates("Landscape").contains(.adaintPPR10kA))
        for category in ["Portrait", "People", "Landscape", "Snow & Winter", "Night", "Other"] {
            XCTAssertFalse(candidates(category).contains { $0.isResearchOnly }, category)
        }

        // AI Auto Enhance on a photo without faces picks the scenery look
        let url = tempDir.appendingPathComponent("portrait_default.jpg")
        try writeSyntheticImage(to: url, width: 320, height: 240, brightness: 0.45, gradient: true)
        _ = await importURLs([url], into: cat)
        await state.refreshCatalog()
        let photo = try XCTUnwrap(state.photos.first)
        state.selectPhoto(photo, openIn: .edit)
        let opened = await waitUntil(timeout: 10.0) { state.renderedImage != nil }
        XCTAssertTrue(opened)
        state.applyAIAuto()
        let applied = await waitUntil(timeout: 10.0) { state.editParams.rsfnet_style != 0 }
        XCTAssertTrue(applied)
        XCTAssertEqual(state.editParams.rsfnet_style, RSFNetStyle.adaintFivek.rawValue)
        XCTAssertEqual(state.editParams.rsfnet_amount, 100)
    }

    // MARK: - 16c. Bulk changes that Undo can't restore

    @MainActor
    func testBulkClearAsksFirstAndSavesBackup() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "bulk_clear")
        var urls: [URL] = []
        for i in 0..<2 {
            let url = tempDir.appendingPathComponent("bulk_\(i).jpg")
            try writeSyntheticImage(to: url, width: 320, height: 240, brightness: 0.3 + Float(i) * 0.2, gradient: true)
            urls.append(url)
        }
        _ = await importURLs(urls, into: cat)
        await state.refreshCatalog()
        let ids = Set(state.photos.map(\.id))
        XCTAssertEqual(ids.count, 2)
        var p = pc_edit_params_t.makeDefault()
        p.exposure = 0.7
        for id in ids {
            cat.saveEdits(photoID: id, params: p, presetID: 0, presetAmount: 1)
            cat.setRating(photoID: id, rating: 4)
        }
        cat.waitForPendingWrites()

        for kind: AppState.BulkAction.Kind in [.clearRating, .clearFlag, .clearLocation, .clearAITags, .removeFavorite, .clearEdits, .remove] {
            state.request(kind, for: ids)
            XCTAssertNotNil(state.pendingBulkAction, "\(kind) on several photos must ask first")
            state.pendingBulkAction = nil
        }
        state.request(.clearAll, for: ids)
        let action = try XCTUnwrap(state.pendingBulkAction)
        for id in ids {
            let (kept, _, _) = await cat.loadEdits(photoID: id)
            XCTAssertEqual(kept.exposure, 0.7, accuracy: 0.001, "Nothing may change before the user confirms")
        }

        await state.perform(action)
        let cleared = await waitUntil(timeout: 5.0) { !state.photos.isEmpty && state.photos.allSatisfy { $0.rating == 0 && !$0.isEdited } }
        XCTAssertTrue(cleared)

        // The copy opens as a catalog of its own and still has the edits and ratings
        let copies = try FileManager.default.contentsOfDirectory(at: cat.backupDirURL, includingPropertiesForKeys: nil)
        XCTAssertEqual(copies.count, 1)
        let restored = CatalogBridge(dbURL: try XCTUnwrap(copies.first), thumbDirURL: tempDir.appendingPathComponent("restored_thumbs"))
        XCTAssertTrue(restored.isOpen)
        for id in ids {
            let (old, _, _) = await restored.loadEdits(photoID: id)
            XCTAssertEqual(old.exposure, 0.7, accuracy: 0.001)
        }
        let again = await cat.backup(onlyIfNoneToday: true)
        XCTAssertNil(again, "The daily copy must not repeat on the same day")
    }

    @MainActor
    func testPresetSuggestionsFollowDetectedPeople() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "people_presets")
        let url = tempDir.appendingPathComponent("people.jpg")
        try writeSyntheticImage(to: url, width: 320, height: 240, brightness: 0.5, gradient: true)
        _ = await importURLs([url], into: cat)
        await state.refreshPresets()
        await state.refreshCatalog()
        state.selectPhoto(try XCTUnwrap(state.photos.first), openIn: .edit)
        let ready = await waitUntil(timeout: 10.0) { state.renderedImage != nil && state.sceneAnalysis != nil }
        XCTAssertTrue(ready)
        state.photos[0].aiCategory = "Portrait"
        state.photos[0].aiFaceCount = 1
        state.recomputeRecommendations()
        let first = state.presets.first { $0.id == state.recommendedPresetIDs.first }
        XCTAssertEqual(first?.category, "Portrait")
        XCTAssertEqual(state.scenePills.first, "People")
        XCTAssertFalse(state.scenePills.contains("Landscape"))
    }

    @MainActor
    func testUnsureLocationGuessesStayBelowTheFloor() throws {
        func guess(_ confidence: Float) -> GeoPrediction {
            GeoPrediction(lat: 29.4, lon: 79.4, confidence: confidence, spreadKm: 900,
                          topkCoords: [(29.4, 79.4), (41.4, -122.2)], topkProbs: [confidence, confidence / 2])
        }
        let unsure = try XCTUnwrap(AppState.computeGeoConsensus([guess(0.001), guess(0.002), guess(0.001)]))
        XCTAssertLessThan(unsure.confidence, AppState.minGeoConfidence, "Many weak guesses must not add up to a confident one")
        let sure = try XCTUnwrap(AppState.computeGeoConsensus([guess(0.3), guess(0.4)]))
        XCTAssertGreaterThan(sure.confidence, AppState.minGeoConfidence)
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
        // The first model load alone takes 12 s when other test processes load models too
        let done = await waitUntil(timeout: 60.0) { !state.isOrganizingAI && state.aiSummary.analyzed == 2 }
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

    // MARK: - 20. AI Magic Batch Auto-Enhance, Keep/Remove Culling & Full Revert

    @MainActor
    func testAIMagicBatchEnhanceCullAndRevert() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "ai_magic")
        let sharpURL = tempDir.appendingPathComponent("magic_sharp.jpg")
        let flatURL = tempDir.appendingPathComponent("magic_flat.jpg")
        try writeSyntheticImage(to: sharpURL, width: 320, height: 240, brightness: 0.50, gradient: true)
        try writeSyntheticImage(to: flatURL, width: 320, height: 240, brightness: 0.03, gradient: false)
        _ = await importURLs([sharpURL, flatURL], into: cat)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 2)

        var opts = AIMagicOptions()
        opts.scope = .all
        opts.enhancePhotos = true
        opts.overwriteExistingEdits = true
        opts.recommendCull = true
        opts.autoApplyFlagsAndRatings = true
        opts.deepAestheticCandidateRanking = false

        state.runAIMagicBatch(options: opts)
        let done = await waitUntil(timeout: 25.0) { !state.isRunningAIMagic && state.lastAIMagicReport != nil }
        XCTAssertTrue(done, "Expected AI Magic batch to complete")

        let report = try XCTUnwrap(state.lastAIMagicReport)
        XCTAssertEqual(report.results.count, 2)
        XCTAssertEqual(report.enhancedCount, 2)

        // Flat extremely dark frame must be flagged for removal
        let flatRes = try XCTUnwrap(report.results.first(where: { $0.filename == "magic_flat.jpg" }))
        XCTAssertEqual(flatRes.verdict, .remove)
        XCTAssertEqual(flatRes.suggestedFlag, Int(PC_FLAG_REJECTED))

        // Persistence check
        await state.refreshCatalog()
        let persistedFlat = try XCTUnwrap(state.photos.first(where: { $0.filename == "magic_flat.jpg" }))
        XCTAssertEqual(persistedFlat.flag, Int(PC_FLAG_REJECTED))
        XCTAssertTrue(persistedFlat.isEdited)

        // Revert All rolls back flags, ratings, and edits
        state.revertLastAIMagic()
        let reverted = await waitUntil(timeout: 5.0) { state.lastAIMagicReport == nil }
        XCTAssertTrue(reverted)
        await state.refreshCatalog()
        let rolledBackFlat = try XCTUnwrap(state.photos.first(where: { $0.filename == "magic_flat.jpg" }))
        XCTAssertEqual(rolledBackFlat.flag, 0)
        XCTAssertEqual(rolledBackFlat.rating, 0)
    }

    // MARK: - 19. Unified Workspace Sidebar Auto-Hide & Esc Return

    @MainActor
    func testUnifiedWorkspaceSidebarAutoHideAndEscReturn() async throws {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "unified_workspace")
        let imgURL = tempDir.appendingPathComponent("unified_test.jpg")
        try writeSyntheticImage(to: imgURL, width: 256, height: 192, brightness: 0.5, gradient: true)
        _ = await importURLs([imgURL], into: cat)
        await state.refreshCatalog()
        let photo = try XCTUnwrap(state.photos.first)

        XCTAssertEqual(state.mode, .catalog)
        XCTAssertTrue(state.showSidebar)

        // Opening a photo smoothly hides the left sidebar
        state.selectPhoto(photo, openIn: .edit)
        XCTAssertEqual(state.mode, .edit)
        XCTAssertFalse(state.showSidebar)

        // Pressing Esc returns to grid and restores previous sidebar visibility
        XCTAssertTrue(state.handleEscapeKey())
        XCTAssertEqual(state.mode, .catalog)
        XCTAssertTrue(state.showSidebar)

        // Selecting a sidebar library view from photo mode switches back to grid
        state.selectPhoto(photo, openIn: .edit)
        XCTAssertEqual(state.mode, .edit)
        state.selectView(.all)
        XCTAssertEqual(state.mode, .catalog)
        XCTAssertTrue(state.showSidebar)
    }

    // MARK: - Data safety

    @MainActor
    private func importedState(_ name: String, count: Int) async throws -> (AppState, CatalogBridge, [URL]) {
        let (state, cat, _, _) = makeIsolatedAppState(subpath: name)
        var urls: [URL] = []
        for i in 0..<count {
            let u = tempDir.appendingPathComponent("\(name)_\(i).jpg")
            try writeSyntheticImage(to: u, width: 320, height: 240, brightness: 0.3 + 0.1 * Float(i), gradient: true)
            urls.append(u)
        }
        _ = await importURLs(urls, into: cat)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, count)
        return (state, cat, urls)
    }

    @MainActor
    func testExportNeverOverwritesFiles() async throws {
        let (state, _, _) = try await importedState("overwrite", count: 1)
        let photo = try XCTUnwrap(state.photos.first)
        let original = try Data(contentsOf: URL(fileURLWithPath: photo.path))
        var s = ExportSettings()
        s.suffix = ""
        s.destinationFolder = tempDir
        s.openInFinder = false
        for _ in 0..<2 {
            state.performExport(settings: s, scope: .active)
            let done = await waitUntil(timeout: 10) { !state.isExporting }
            XCTAssertTrue(done)
        }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: photo.path)), original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("overwrite_0-2.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("overwrite_0-3.jpg").path))
    }

    @MainActor
    func testEditStaysWithItsPhotoWhenFilterHidesIt() async throws {
        let (state, cat, _) = try await importedState("filter", count: 2)
        let a = state.photos[0], b = state.photos[1]
        state.selectPhoto(a, openIn: .edit)
        let loaded = await waitUntil(timeout: 10) { !state.isLoadingPhoto && state.renderedImage != nil }
        XCTAssertTrue(loaded)
        state.updateParams({ $0.exposure = 1.25 }, commit: true)
        state.searchText = b.filename
        await state.refreshCatalog()
        XCTAssertEqual(state.activePhotoID, b.id)
        let switched = await waitUntil(timeout: 10) { !state.isLoadingPhoto && state.editParams.exposure == 0 }
        XCTAssertTrue(switched, "The new active photo must show its own edits")
        state.updateParams({ $0.contrast = 10 }, commit: true)
        state.flushPendingEdits()
        let (pa, _, _) = await cat.loadEdits(photoID: a.id)
        let (pb, _, _) = await cat.loadEdits(photoID: b.id)
        XCTAssertEqual(pa.exposure, 1.25, accuracy: 0.001)
        XCTAssertEqual(pb.exposure, 0, accuracy: 0.001)
        XCTAssertEqual(pb.contrast, 10, accuracy: 0.001)
    }

    @MainActor
    func testLastEditIsWrittenOnQuit() async throws {
        let (state, cat, _) = try await importedState("quit", count: 1)
        let p = state.photos[0]
        state.selectPhoto(p, openIn: .edit)
        _ = await waitUntil(timeout: 10) { !state.isLoadingPhoto && state.renderedImage != nil }
        state.updateParams({ $0.exposure = 0.75 }, commit: false)
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)
        let (saved, _, _) = await cat.loadEdits(photoID: p.id)
        XCTAssertEqual(saved.exposure, 0.75, accuracy: 0.001)
    }

    @MainActor
    func testBatchPresetKeepsCrops() async throws {
        let (state, cat, _) = try await importedState("batch", count: 3)
        await state.refreshPresets()
        let preset = try XCTUnwrap(state.presets.first)
        for (i, ph) in state.photos.enumerated() {
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_CROP)
            p.crop_x = 0.1; p.crop_w = 0.5 + 0.1 * Float(i); p.rotate_steps = 1
            cat.saveEdits(photoID: ph.id, params: p, presetID: 0, presetAmount: 1)
        }
        state.selectPhoto(state.photos[0], openIn: .edit)
        _ = await waitUntil(timeout: 10) { !state.isLoadingPhoto && state.editParams.rotate_steps == 1 }
        state.applyPresetToPhotos(preset, photoIDs: Set(state.photos.map(\.id)))
        let ids = state.photos.map(\.id)
        let done = await waitUntil(timeout: 5) { state.photos.allSatisfy { $0.activePresetID == preset.id } }
        XCTAssertTrue(done)
        for (i, id) in ids.enumerated() {
            let (p, pid, _) = await cat.loadEdits(photoID: id)
            XCTAssertEqual(pid, preset.id)
            XCTAssertEqual(p.crop_w, 0.5 + 0.1 * Float(i), accuracy: 0.001)
            XCTAssertEqual(p.rotate_steps, 1)
            XCTAssertNotEqual(p.enabled_tools & UInt32(PC_TOOL_CROP), 0)
        }
    }

    @MainActor
    func testSecondImportWaitsForTheFirst() async throws {
        let (state, _, _, _) = makeIsolatedAppState(subpath: "queue")
        var dirs: [URL] = []
        for d in 0..<2 {
            let dir = tempDir.appendingPathComponent("queue_src\(d)")
            for i in 0..<12 { try writeSyntheticImage(to: dir.appendingPathComponent("q\(d)_\(i).jpg"), gradient: true) }
            dirs.append(dir)
        }
        state.enqueueImport(urls: [dirs[0]])
        state.enqueueImport(urls: [dirs[1]])
        let done = await waitUntil(timeout: 20) { !state.isImporting }
        XCTAssertTrue(done)
        XCTAssertEqual(state.photos.count, 24)
    }

    @MainActor
    func testPresetFileImportKeepsItsOwnSettings() async throws {
        let (state, _, _) = try await importedState("pcpreset", count: 1)
        var rec = pc_preset_record_t()
        writeCString("From File", to: &rec.name)
        writeCString("Custom", to: &rec.category)
        rec.params = .makeDefault()
        rec.params.contrast = 33
        let url = tempDir.appendingPathComponent("x.pcpreset")
        XCTAssertEqual(url.path.withCString { pc_preset_export_file(&rec, $0) }, PC_OK)
        state.updateParams({ $0.contrast = -20 }, commit: true)
        await state.importPreset(from: url)
        let preset = try XCTUnwrap(state.presets.first { $0.name == "From File" })
        XCTAssertEqual(preset.params.contrast, 33, accuracy: 0.001)
        XCTAssertEqual(state.editParams.contrast, -20, accuracy: 0.001)
    }

    @MainActor
    func testAIMagicDefaultsAreSafeAndRevertSurvivesRestart() async throws {
        let d = AIMagicOptions()
        XCTAssertFalse(d.overwriteExistingEdits)
        XCTAssertFalse(d.autoApplyFlagsAndRatings)

        let (state, cat, _) = try await importedState("magic_undo", count: 2)
        let mine = state.photos[0].id, other = state.photos[1].id
        var p = pc_edit_params_t.makeDefault()
        p.exposure = 0.4
        cat.saveEdits(photoID: mine, params: p, presetID: 7, presetAmount: 0.6)
        await state.refreshCatalog()
        var o = AIMagicOptions()
        o.overwriteExistingEdits = true
        o.autoApplyFlagsAndRatings = true
        state.runAIMagicBatch(options: o)
        let ran = await waitUntil(timeout: 25) { !state.isRunningAIMagic && state.lastAIMagicReport != nil }
        XCTAssertTrue(ran)

        let again = AppState(catalog: CatalogBridge(dbURL: cat.dbURL, thumbDirURL: cat.thumbDirURL), autoBootstrap: false)
        XCTAssertEqual(again.aiMagicUndo?.entries.count, 2)
        // A later manual edit must survive the revert
        var manual = pc_edit_params_t.makeDefault()
        manual.exposure = -1
        again.catalog.saveEdits(photoID: other, params: manual, presetID: 0, presetAmount: 1)
        again.revertLastAIMagic()
        let reverted = await waitUntil(timeout: 5) { again.aiMagicUndo == nil }
        XCTAssertTrue(reverted)
        let (a, pid, amt) = await again.catalog.loadEdits(photoID: mine)
        XCTAssertEqual(a.exposure, 0.4, accuracy: 0.001)
        XCTAssertEqual(pid, 7)
        XCTAssertEqual(amt, 0.6, accuracy: 0.001)
        let (b, _, _) = await again.catalog.loadEdits(photoID: other)
        XCTAssertEqual(b.exposure, -1, accuracy: 0.001)
    }

    func testSharpnessSeparatesFocusFromBlur() throws {
        // A crisp subject on a smooth background, and the same frame out of focus
        func frame(soft: Bool) throws -> ManagedImage {
            let url = tempDir.appendingPathComponent("focus_\(soft).png")
            var ptr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_image_create(1400, 934, &ptr), PC_OK)
            let img = ptr!
            defer { pc_image_free(img) }
            for y in 0..<934 {
                for x in 0..<1400 {
                    var v: Float = 0.6 + 0.1 * Float(x) / 1400
                    if (500..<900).contains(x), (300..<700).contains(y) {
                        let s = sin(Float(x) * 0.35) * sin(Float(y) * 0.35)
                        let fade = sin(Float(x - 500) / 400 * .pi) * sin(Float(y - 300) / 400 * .pi)
                        v = soft ? v + fade * 0.3 * sin(Float(x) * 0.05) * sin(Float(y) * 0.05) : (s > 0 ? 0.8 : 0.2)
                    }
                    let i = (y * 1400 + x) * 4
                    for k in 0..<3 { img.pointee.pixels[i + k] = v }
                    img.pointee.pixels[i + 3] = 1
                }
            }
            var o = pc_export_options_t(format: Int32(PC_EXPORT_PNG), quality: 90, bit_depth: 8, resize_mode: 0, resize_value: 0, color_space: 0)
            XCTAssertEqual(pc_image_export(img, url.path, &o), PC_OK)
            return try XCTUnwrap(ManagedImage.load(path: url.path, maxDim: 0, halfSizeRaw: false))
        }
        XCTAssertGreaterThan(AICatalogEngine.sharpness(of: try frame(soft: false), faceBBoxBottomLeft: nil), 0.6)
        XCTAssertLessThan(AICatalogEngine.sharpness(of: try frame(soft: true), faceBBoxBottomLeft: nil), 0.2)
    }

    // MARK: - Catalog behaviour

    @MainActor
    func testRecentShowsNewestImportsInAnySort() async throws {
        let (state, cat, _, thumbs) = makeIsolatedAppState(subpath: "recent")
        let src = tempDir.appendingPathComponent("r.jpg")
        try writeSyntheticImage(to: src)
        let prepared = try XCTUnwrap(CatalogBridge.prepareImport(path: src.path, thumbDir: thumbs.path))
        for i in 0..<50 {
            _ = await cat.upsertPrepared(path: "/x/\(String(format: "%02d", i)).jpg", exif: prepared.0, thumbPath: prepared.1)
        }
        state.activeView = .recent
        state.sortField = .name
        state.sortDesc = false
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.map(\.filename), (10..<50).map { String(format: "%02d.jpg", $0) })
    }

    @MainActor
    func testCatalogDefaultsToDateTakenWithDeterministicBurstOrder() async throws {
        let (state, cat, _, thumbs) = makeIsolatedAppState(subpath: "date_sort")
        XCTAssertEqual(state.sortField, .dateTaken)
        XCTAssertTrue(state.sortDesc)

        let src = tempDir.appendingPathComponent("d.jpg")
        try writeSyntheticImage(to: src)
        let prepared = try XCTUnwrap(CatalogBridge.prepareImport(path: src.path, thumbDir: thumbs.path))

        let rows: [(String, String)] = [
            ("U_000.jpg", ""),
            ("B_002.jpg", "2026-12-22 08:52:16"),
            ("A_001.jpg", "2026-12-22 08:52:16"),
            ("C_003.jpg", "2026-12-24 14:00:00")
        ]
        for (name, dateTaken) in rows {
            var ex = prepared.0
            writeCString(dateTaken, to: &ex.date_taken)
            _ = await cat.upsertPrepared(path: "/x/\(name)", exif: ex, thumbPath: prepared.1)
        }

        await state.refreshCatalog()
        XCTAssertEqual(state.photos.map(\.filename), ["C_003.jpg", "B_002.jpg", "A_001.jpg", "U_000.jpg"])

        state.sortDesc = false
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.map(\.filename), ["A_001.jpg", "B_002.jpg", "C_003.jpg", "U_000.jpg"])
    }

    @MainActor
    func testCmdCopyPasteStyleAndMultiSelectEffectApplication() async throws {
        let (state, cat, _) = try await importedState("cmd_style_sync", count: 3)
        await state.refreshPresets()
        let preset = try XCTUnwrap(state.presets.first)
        let p0 = state.photos[0]
        let p1 = state.photos[1]
        let p2 = state.photos[2]

        // Distinct per-photo crops must stay untouched by style copy/paste & multi-select edits
        var crop0 = pc_edit_params_t.makeDefault(); crop0.crop_x = 0.05; crop0.crop_w = 0.85
        var crop1 = pc_edit_params_t.makeDefault(); crop1.crop_x = 0.12; crop1.crop_w = 0.72
        var crop2 = pc_edit_params_t.makeDefault(); crop2.crop_x = 0.20; crop2.crop_w = 0.65
        cat.saveEdits(photoID: p0.id, params: crop0, presetID: 0, presetAmount: 1.0)
        cat.saveEdits(photoID: p1.id, params: crop1, presetID: 0, presetAmount: 1.0)
        cat.saveEdits(photoID: p2.id, params: crop2, presetID: 0, presetAmount: 1.0)

        state.selectPhoto(p0, openIn: .edit)
        let loadedP0 = await waitUntil(timeout: 5.0) { state.activePhotoID == p0.id }
        XCTAssertTrue(loadedP0)
        state.updateParams({
            $0.exposure = 1.25
            $0.contrast = 22
        }, commit: true)
        state.activePresetID = preset.id
        state.presetAmount = 0.8

        // 1. Text field focus guard: selected text uses NSTextView copy, editable field uses paste
        let selectedTV = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        selectedTV.string = "hello"
        selectedTV.setSelectedRange(NSRange(location: 0, length: 5))
        selectedTV.isEditable = true
        XCTAssertTrue(state.handleCopyShortcut(firstResponder: selectedTV))
        XCTAssertNil(state.clipboardParams)

        // 2. ⌘C copies active style + preset metadata when no text is selected
        XCTAssertTrue(state.handleCopyShortcut(firstResponder: nil))
        XCTAssertEqual(state.clipboardParams?.exposure ?? 0, 1.25, accuracy: 0.001)

        let editableTV = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        editableTV.isEditable = true
        state.selectedPhotoIDs = [p0.id, p1.id, p2.id]
        XCTAssertTrue(state.handlePasteShortcut(firstResponder: editableTV))
        let (_, _, _) = await cat.loadEdits(photoID: p1.id)
        let unchangedP1 = await cat.loadEdits(photoID: p1.id).0
        XCTAssertEqual(unchangedP1.exposure, 0, accuracy: 0.001)

        func waitUntilAsync(timeout: TimeInterval = 5.0, _ cond: () async -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if await cond() { return true }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            return await cond()
        }

        // 3. ⌘V pastes style to all 3 selected photos while preserving each photo's crop
        XCTAssertTrue(state.handlePasteShortcut(firstResponder: nil))
        let pastedAll = await waitUntilAsync {
            let e1 = await cat.loadEdits(photoID: p1.id)
            let e2 = await cat.loadEdits(photoID: p2.id)
            return abs(e1.0.exposure - 1.25) < 0.01 && abs(e2.0.exposure - 1.25) < 0.01
                && e1.1 == preset.id && e2.1 == preset.id
        }
        XCTAssertTrue(pastedAll)
        let afterPaste1 = await cat.loadEdits(photoID: p1.id).0
        let afterPaste2 = await cat.loadEdits(photoID: p2.id).0
        XCTAssertEqual(afterPaste1.crop_x, 0.12, accuracy: 0.001)
        XCTAssertEqual(afterPaste2.crop_w, 0.65, accuracy: 0.001)

        // 4. Opening an already-selected photo in Edit preserves multi-selection
        state.selectedPhotoIDs = [p0.id, p1.id, p2.id]
        state.selectPhoto(p0, openIn: .edit)
        XCTAssertEqual(state.selectedPhotoIDs, Set([p0.id, p1.id, p2.id]))

        // 5. Applying a preset applies it to all 3 selected photos
        let preset2 = state.presets.count > 1 ? state.presets[1] : preset
        state.applyPreset(preset2, amount: 1.0)
        let presetAll = await waitUntilAsync {
            let e1 = await cat.loadEdits(photoID: p1.id)
            let e2 = await cat.loadEdits(photoID: p2.id)
            return e1.1 == preset2.id && e2.1 == preset2.id && abs(e1.2 - 1.0) < 0.01
        }
        XCTAssertTrue(presetAll)

        // 6. Committing a slider edit propagates only changed groups while preserving crops
        state.updateParams({ $0.temperature = 28 }, commit: true)
        let sliderAll = await waitUntilAsync {
            let e1 = await cat.loadEdits(photoID: p1.id).0
            let e2 = await cat.loadEdits(photoID: p2.id).0
            return abs(e1.temperature - 28) < 0.1 && abs(e2.temperature - 28) < 0.1
        }
        XCTAssertTrue(sliderAll)
        let final1 = await cat.loadEdits(photoID: p1.id).0
        let final2 = await cat.loadEdits(photoID: p2.id).0
        XCTAssertEqual(final1.crop_x, 0.12, accuracy: 0.001)
        XCTAssertEqual(final2.crop_w, 0.65, accuracy: 0.001)
    }

    @MainActor
    func testUnopenableCatalogIsReported() throws {
        let blocker = tempDir.appendingPathComponent("not_a_folder")
        try Data().write(to: blocker)
        let cat = CatalogBridge(dbURL: blocker.appendingPathComponent("c.sqlite3"), thumbDirURL: tempDir.appendingPathComponent("t"))
        XCTAssertFalse(cat.isOpen)
        XCTAssertNotNil(AppState(catalog: cat, autoBootstrap: false).catalogError)
    }

    @MainActor
    func testThumbnailsFollowEditsAndSourceChanges() async throws {
        let (state, cat, urls) = try await importedState("thumbs", count: 1)
        let photo = state.photos[0]
        func brightness(_ path: String) -> Float {
            ManagedImage.load(path: path, maxDim: 0, halfSizeRaw: false)?.analyzeScene().meanLuma ?? -1
        }
        let base = brightness(photo.thumbPath)
        var p = pc_edit_params_t.makeDefault()
        p.exposure = 1.5
        cat.saveEdits(photoID: photo.id, params: p, presetID: 0, presetAmount: 1)
        await state.refreshCatalog()
        let edited = try XCTUnwrap(state.photos[0].editedThumbPath)
        let made = await waitUntil(timeout: 10) { FileManager.default.fileExists(atPath: edited) }
        XCTAssertTrue(made)
        XCTAssertGreaterThan(brightness(edited), base + 0.05)
        XCTAssertEqual(brightness(photo.thumbPath), base, accuracy: 0.001)

        // Resetting the edits goes back to the original thumbnail
        await cat.clearEdits(photoIDs: [photo.id])
        await state.refreshCatalog()
        XCTAssertNil(state.photos[0].editedThumbPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: edited))

        // Re-importing a changed file renews the thumbnail
        try writeSyntheticImage(to: urls[0], width: 320, height: 240, brightness: 0.95)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: urls[0].path)
        _ = await importURLs(urls, into: cat)
        XCTAssertGreaterThan(brightness(photo.thumbPath), base + 0.1)
    }

    @MainActor
    func testUnifiedKeyboardShortcutsLayoutAndCommandHold() async throws {
        let (state, _, _) = try await importedState("shortcuts", count: 3)
        XCTAssertEqual(state.photos.count, 3)

        let p0 = state.photos[0]
        let p1 = state.photos[1]
        state.selectPhoto(p0)
        state.mode = .edit
        state.autoAdvanceCulling = false

        // Bare shortcuts with Russian Cyrillic characters
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x07, modifiers: [], characters: "ч", firstResponder: nil)) // X = Reject
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, -1)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x23, modifiers: [], characters: "з", firstResponder: nil)) // P = Pick
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, 1)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x20, modifiers: [], characters: "г", firstResponder: nil)) // U = Clear Flag
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, 0)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x03, modifiers: [], characters: "а", firstResponder: nil)) // F = Favorite
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.isFavorite, true)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x15, modifiers: [], characters: "4", firstResponder: nil)) // 4 stars
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.rating, 4)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x57, modifiers: [], characters: "5", firstResponder: nil)) // Numpad 5 stars
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.rating, 5)

        let initialCompare = state.isCompareMode
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x08, modifiers: [], characters: "с", firstResponder: nil)) // C = Compare
        XCTAssertNotEqual(state.isCompareMode, initialCompare)
        state.isCompareMode = false

        let initialClipping = state.showClippingOverlay
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x26, modifiers: [], characters: "о", firstResponder: nil)) // J = Clipping
        XCTAssertNotEqual(state.showClippingOverlay, initialClipping)

        let initialSplit = state.showBeforeAfterSplit
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x2A, modifiers: [], characters: "\\", firstResponder: nil)) // \ = Split
        XCTAssertNotEqual(state.showBeforeAfterSplit, initialSplit)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x00, modifiers: [.shift], characters: "Ф", firstResponder: nil)) // ⇧A = Auto-Advance
        XCTAssertTrue(state.autoAdvanceCulling)
        state.autoAdvanceCulling = false

        let initialFocusMask = state.showFocusMask
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x03, modifiers: [.option], characters: "ƒ", firstResponder: nil)) // ⌥F = Focus Mask
        XCTAssertNotEqual(state.showFocusMask, initialFocusMask)

        let initialWB = state.isPickingWB
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x0D, modifiers: [.option], characters: "∑", firstResponder: nil)) // ⌥W = WB Eyedropper
        XCTAssertNotEqual(state.isPickingWB, initialWB)
        state.isPickingWB = false

        // Navigation, Esc to grid, Return / Numpad Enter to Edit
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x7C, modifiers: [], characters: nil, firstResponder: nil)) // Right arrow
        XCTAssertEqual(state.activePhotoID, p1.id)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x7B, modifiers: [], characters: nil, firstResponder: nil)) // Left arrow
        XCTAssertEqual(state.activePhotoID, p0.id)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x35, modifiers: [], characters: nil, firstResponder: nil)) // Esc -> catalog
        XCTAssertEqual(state.mode, .catalog)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x24, modifiers: [], characters: "\r", firstResponder: nil)) // Return -> edit
        XCTAssertEqual(state.mode, .edit)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x35, modifiers: [], characters: nil, firstResponder: nil)) // Esc -> catalog
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x4C, modifiers: [], characters: "\r", firstResponder: nil)) // Numpad Enter -> edit
        XCTAssertEqual(state.mode, .edit)

        // Command-held fallbacks for displayed bare badges (including Cyrillic chars)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x07, modifiers: [.command], characters: "ч", firstResponder: nil)) // ⌘X = Reject
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, -1)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x23, modifiers: [.command], characters: "з", firstResponder: nil)) // ⌘P = Pick
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, 1)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x20, modifiers: [.command], characters: "г", firstResponder: nil)) // ⌘U = Clear Flag
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, 0)

        let clipBeforeCmdJ = state.showClippingOverlay
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x26, modifiers: [.command], characters: "о", firstResponder: nil)) // ⌘J
        XCTAssertNotEqual(state.showClippingOverlay, clipBeforeCmdJ)

        let splitBeforeCmdSlash = state.showBeforeAfterSplit
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x2A, modifiers: [.command], characters: "\\", firstResponder: nil)) // ⌘\
        XCTAssertNotEqual(state.showBeforeAfterSplit, splitBeforeCmdSlash)

        state.mode = .catalog
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x24, modifiers: [.command], characters: "\r", firstResponder: nil)) // ⌘↩
        XCTAssertEqual(state.mode, .edit)

        // Command / Shift+Command / Option+Command with Cyrillic chars
        state.updateParams({ $0.exposure = 1.1 }, commit: true)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x08, modifiers: [.command], characters: "с", firstResponder: nil)) // ⌘C
        XCTAssertEqual(state.clipboardParams?.exposure ?? 0, 1.1, accuracy: 0.001)

        state.updateParams({ $0.exposure = 0.0 }, commit: true)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x09, modifiers: [.command], characters: "м", firstResponder: nil)) // ⌘V
        XCTAssertEqual(state.editParams.exposure, 1.1, accuracy: 0.001)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x0F, modifiers: [.command, .shift], characters: "К", firstResponder: nil)) // ⇧⌘R
        XCTAssertEqual(state.editParams.exposure, 0.0, accuracy: 0.001)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x0E, modifiers: [.command], characters: "у", firstResponder: nil)) // ⌘E
        XCTAssertTrue(state.showExportSheet)
        state.showExportSheet = false

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x03, modifiers: [.command], characters: "а", firstResponder: nil)) // ⌘F
        XCTAssertEqual(state.mode, .catalog)
        XCTAssertTrue(state.showFilterPopover)
        state.showFilterPopover = false

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x13, modifiers: [.command], characters: "2", firstResponder: nil)) // ⌘2
        XCTAssertEqual(state.mode, .edit)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x12, modifiers: [.command], characters: "1", firstResponder: nil)) // ⌘1
        XCTAssertEqual(state.mode, .catalog)

        let baseZoom = state.zoomScale
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x18, modifiers: [.command], characters: "=", firstResponder: nil)) // ⌘=
        XCTAssertGreaterThan(state.zoomScale, baseZoom)
        let zoomedOnce = state.zoomScale
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x18, modifiers: [.command, .shift], characters: "+", firstResponder: nil)) // ⇧⌘=
        XCTAssertGreaterThan(state.zoomScale, zoomedOnce)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x1B, modifiers: [.command], characters: "-", firstResponder: nil)) // ⌘-
        XCTAssertEqual(state.zoomScale, zoomedOnce, accuracy: 0.01)
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x1D, modifiers: [.command], characters: "0", firstResponder: nil)) // ⌘0
        XCTAssertEqual(state.zoomScale, 1.0, accuracy: 0.01)

        let sidebarBefore = state.showSidebar
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x01, modifiers: [.command, .option], characters: "ы", firstResponder: nil)) // ⌥⌘S
        XCTAssertNotEqual(state.showSidebar, sidebarBefore)

        let inspectorBefore = state.showInspector
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x22, modifiers: [.command, .option], characters: "ш", firstResponder: nil)) // ⌥⌘I
        XCTAssertNotEqual(state.showInspector, inspectorBefore)

        let filmstripBefore = state.showFilmstrip
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x03, modifiers: [.command, .shift], characters: "А", firstResponder: nil)) // ⇧⌘F
        XCTAssertNotEqual(state.showFilmstrip, filmstripBefore)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x2E, modifiers: [.command, .shift], characters: "Ь", firstResponder: nil)) // ⇧⌘M
        XCTAssertTrue(state.showAIMagicSheet)
        // Modal overlay blocks shortcuts
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x07, modifiers: [], characters: "x", firstResponder: nil))
        state.showAIMagicSheet = false

        // ⌘A selects all, X rejects all 3, 4 rates all 3, ⌘D deselects all
        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x00, modifiers: [.command], characters: "ф", firstResponder: nil)) // ⌘A
        XCTAssertEqual(state.selectedPhotoIDs.count, 3)

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x07, modifiers: [], characters: "ч", firstResponder: nil)) // X rejects all
        XCTAssertTrue(state.photos.allSatisfy { $0.flag == -1 })

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x15, modifiers: [], characters: "4", firstResponder: nil)) // 4 rates all
        XCTAssertTrue(state.photos.allSatisfy { $0.rating == 4 })

        XCTAssertTrue(state.handleKeyShortcut(keyCode: 0x02, modifiers: [.command], characters: "в", firstResponder: nil)) // ⌘D
        XCTAssertTrue(state.selectedPhotoIDs.isEmpty)

        // Text-field safety: editable visible NSTextView blocks bare and text-editing shortcuts
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        tv.isEditable = true
        tv.string = "hello"
        tv.setSelectedRange(NSRange(location: 0, length: 5))

        state.selectPhoto(p0)
        state.setFlag(0, for: [p0.id])
        state.setRating(0, for: [p0.id])
        state.mode = .catalog
        state.clipboardParams = pc_edit_params_t.makeDefault()

        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x07, modifiers: [], characters: "x", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x23, modifiers: [], characters: "p", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x15, modifiers: [], characters: "4", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x7B, modifiers: [], characters: nil, firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x24, modifiers: [], characters: "\r", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x09, modifiers: [.command], characters: "v", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x06, modifiers: [.command], characters: "z", firstResponder: tv))
        XCTAssertFalse(state.handleKeyShortcut(keyCode: 0x07, modifiers: [.command], characters: "x", firstResponder: tv))
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.flag, 0)
        XCTAssertEqual(state.photos.first(where: { $0.id == p0.id })?.rating, 0)
        XCTAssertEqual(state.mode, .catalog)
    }

    func testNativeCVLMInvalidPathAndEndToEnd() async throws {
        var errBuf = [CChar](repeating: 0, count: 512)
        let badSt = "/nonexistent/model.gguf".withCString { mp in
            "/nonexistent/mmproj.gguf".withCString { pp in
                pc_vlm_init(mp, pp, &errBuf, errBuf.count)
            }
        }
        XCTAssertNotEqual(badSt, PC_OK)
        XCTAssertFalse(String(cString: errBuf).isEmpty)

        guard VLMRetouchWorker.areModelsPresent else {
            throw XCTSkip("Qwen3.5-4B GGUF models not present in Application Support")
        }

        let imgURL = tempDir.appendingPathComponent("vlm_test.jpg")
        try writeSyntheticImage(to: imgURL, width: 320, height: 240, brightness: 0.35)
        let img = try XCTUnwrap(ManagedImage.load(path: imgURL.path, maxDim: 512, halfSizeRaw: false))

        let telemetry = VLMPhotoTelemetry(
            mean_luma: 0.35, dynamic_range: 0.4, warmth: -0.05, saturation: 0.25,
            shadow_clip_pct: 1.5, highlight_clip_pct: 0.0,
            is_portrait: false, blemish_count: 0,
            eye_dimness: 0, undereye_darkness: 0, skin_unevenness: 0, face_underexposure: 0,
            iso: 400, aperture: 4.0, focal_mm: 50.0, is_raw: false
        )

        let plan = try await VLMRetouchWorker.shared.analyze(
            image: img,
            userPrompt: "Natural crisp edit",
            telemetry: telemetry
        ) { _ in }
        defer { VLMRetouchWorker.shared.shutdown() }

        XCTAssertFalse(plan.scene.isEmpty)
        XCTAssertFalse(plan.diagnosis.isEmpty)
        XCTAssertFalse(plan.plan.isEmpty)
        XCTAssertTrue(
            ["none", "rsfnet_ppr10k_a", "rsfnet_ppr10k_b", "rsfnet_ppr10k_c",
             "rsfnet_fivek", "seplut_ppr10k_a", "seplut_fivek", "adaint_ppr10k_a", "adaint_fivek"]
                .contains(plan.base_model.lowercased())
        )
        XCTAssertGreaterThan(plan.inference_ms ?? 0, 0)
        print("[NativeCVLM] scene='\(plan.scene)' base=\(plan.base_model) infer=\(Int(plan.inference_ms ?? 0))ms")
    }

    // MARK: - 18. Lightroom / Luminar / Capture One Pro Tools Suite

    @MainActor
    func testCalibrationPointColorVectorscopeMasksAndSpeedEdit() async throws {
        // Synthetic colored image: left red, right cyan
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(128, 96, &imgPtr), PC_OK)
        let img = ManagedImage(try XCTUnwrap(imgPtr))
        for y in 0..<96 {
            for x in 0..<128 {
                let idx = (y * 128 + x) * 4
                if x < 64 {
                    img.ptr.pointee.pixels[idx + 0] = 0.85
                    img.ptr.pointee.pixels[idx + 1] = 0.22
                    img.ptr.pointee.pixels[idx + 2] = 0.18
                } else {
                    img.ptr.pointee.pixels[idx + 0] = 0.16
                    img.ptr.pointee.pixels[idx + 1] = 0.72
                    img.ptr.pointee.pixels[idx + 2] = 0.84
                }
                img.ptr.pointee.pixels[idx + 3] = 1.0
            }
        }

        // 1. Vectorscope produces non-zero chroma bins
        let scope = img.computeVectorscope()
        XCTAssertGreaterThan(scope.maxCount, 0)

        // 2. Camera Calibration changes pixels and round-trips through JSON
        var calParams = pc_edit_params_t.makeDefault()
        calParams.cal_blue_hue = -60
        calParams.cal_red_sat = 45
        calParams.cal_shadow_tint = 20
        XCTAssertTrue(calParams.isToolModified(UInt32(PC_TOOL_CALIBRATION)))
        let calOut = try XCTUnwrap(img.process(params: calParams, applyCrop: false))
        XCTAssertNotEqual(calOut.ptr.pointee.pixels[0], img.ptr.pointee.pixels[0])

        var jsonC: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&calParams, &jsonC), PC_OK)
        let jsonStr = String(cString: try XCTUnwrap(jsonC))
        pc_free_string(jsonC)
        var parsed = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(jsonStr, &parsed), PC_OK)
        XCTAssertEqual(parsed.cal_blue_hue, -60, accuracy: 0.01)
        XCTAssertEqual(parsed.cal_red_sat, 45, accuracy: 0.01)

        // 3. Point Color shifts sampled red hue without shifting far cyan pixels much
        let redHSL = try XCTUnwrap(img.sampleHSL(nx: 0.2, ny: 0.5))
        var pcParams = pc_edit_params_t.makeDefault()
        var slot = pc_point_color_t()
        slot.enabled = 1
        slot.src_h = redHSL.h
        slot.src_s = redHSL.s
        slot.src_l = redHSL.l
        slot.range = 30
        slot.shift_h = 80
        pcParams.setPointColor(slot, at: 0)
        XCTAssertTrue(pcParams.isToolModified(UInt32(PC_TOOL_POINT_COLOR)))
        let pcOut = try XCTUnwrap(img.process(params: pcParams, applyCrop: false))
        let shiftedG = pcOut.ptr.pointee.pixels[(48 * 128 + 20) * 4 + 1]
        let origG = img.ptr.pointee.pixels[(48 * 128 + 20) * 4 + 1]
        XCTAssertGreaterThan(abs(shiftedG - origG), 0.1)
        let farR = pcOut.ptr.pointee.pixels[(48 * 128 + 105) * 4 + 0]
        XCTAssertEqual(farR, 0.16, accuracy: 0.03)

        // 4. Local Masks: Radial + Subtract + AI Subject alpha registry + red overlay + local exposure
        var maskParams = pc_edit_params_t.makeDefault()
        var m0 = pc_mask_layer_t()
        m0.id = 9001; m0.enabled = 1; m0.type = Int32(PC_MASK_RADIAL)
        m0.opacity = 100; m0.feather = 20; m0.x0 = 0.5; m0.y0 = 0.5; m0.rx = 0.45; m0.ry = 0.45
        m0.exposure = 1.2
        maskParams.addMaskLayer(m0)

        var m1 = pc_mask_layer_t()
        m1.id = 9002; m1.enabled = 1; m1.type = Int32(PC_MASK_LUMA_RANGE)
        m1.combine_op = Int32(PC_MASK_OP_SUBTRACT)
        m1.opacity = 100; m1.range_min = 0.0; m1.range_max = 0.2
        maskParams.addMaskLayer(m1)

        let maskOut = try XCTUnwrap(img.process(params: maskParams, applyCrop: false))
        let centerLuma = maskOut.ptr.pointee.pixels[(48 * 128 + 64) * 4 + 1]
        XCTAssertGreaterThan(centerLuma, img.ptr.pointee.pixels[(48 * 128 + 64) * 4 + 1] + 0.05)

        var ovPtr: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_mask_render_overlay(img.ptr, &maskParams, 0, &ovPtr), PC_OK)
        XCTAssertNotNil(ovPtr)
        if let ov = ovPtr {
            XCTAssertEqual(ov.pointee.width, 128)
            pc_rgba8_free(ov)
        }

        // AI Subject alpha registry
        let alpha = [UInt8](repeating: 255, count: 16 * 16)
        alpha.withUnsafeBufferPointer { pc_mask_set_ai_alpha(9003, $0.baseAddress, 16, 16) }
        pc_mask_clear_ai_alphas()

        // 5. Speed Edit delta updates exposure and commits undo
        let (state, _, _) = try await importedState("speed_edit", count: 1)
        state.selectPhoto(state.photos[0], openIn: .edit)
        state.activeSpeedEdit = .exposure
        let prevExp = state.editParams.exposure
        state.applySpeedEditDelta(25)
        XCTAssertGreaterThan(state.editParams.exposure, prevExp + 0.1)
        state.activeSpeedEdit = nil
        state.commitUndoSnapshot()
        XCTAssertTrue(state.canUndo)
    }

    @MainActor
    func testHDRVirtualCopiesXMPSidecarAndLensProfiles() async throws {
        // 1. HDR float16 conversion preserves extended values > 1.0
        var hdrPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(32, 32, &hdrPtr), PC_OK)
        let hdrImg = ManagedImage(try XCTUnwrap(hdrPtr))
        hdrImg.ptr.pointee.is_linear = 1
        for i in 0..<(32 * 32) {
            hdrImg.ptr.pointee.pixels[i * 4 + 0] = 2.4
            hdrImg.ptr.pointee.pixels[i * 4 + 1] = 1.6
            hdrImg.ptr.pointee.pixels[i * 4 + 2] = 0.8
            hdrImg.ptr.pointee.pixels[i * 4 + 3] = 1.0
        }
        var f16: UnsafeMutablePointer<UInt16>?
        var hw: Int32 = 0, hh: Int32 = 0
        XCTAssertEqual(pc_image_to_rgba16f(hdrImg.ptr, &f16, &hw, &hh), PC_OK)
        XCTAssertNotNil(f16)
        free(f16)
        XCTAssertNotNil(makeHDRCGImage(from: hdrImg))

        let heicURL = tempDir.appendingPathComponent("hdr_test.heic")
        let heicOpts = pc_export_options_t(
            format: Int32(PC_EXPORT_HEIC_HDR), quality: 90, bit_depth: 16,
            resize_mode: Int32(PC_RESIZE_NONE), resize_value: 0, color_space: Int32(PC_CS_DISPLAY_P3)
        )
        XCTAssertEqual(hdrImg.export(to: heicURL.path, options: heicOpts), PC_OK)
        XCTAssertTrue(FileManager.default.fileExists(atPath: heicURL.path))

        // 2. Virtual Copies share source path with independent edits & survive re-import
        let (state, cat, urls) = try await importedState("vcopies", count: 1)
        let orig = state.photos[0]
        let maybeCopyID = await cat.createVirtualCopy(photoID: orig.id, copyName: "B&W Edit")
        let copyID = try XCTUnwrap(maybeCopyID)
        var copyParams = pc_edit_params_t.makeDefault()
        copyParams.bw_enabled = 1
        copyParams.exposure = 0.75
        cat.saveEdits(photoID: copyID, params: copyParams, presetID: 0, presetAmount: 1.0)
        cat.waitForPendingWrites()
        _ = await importURLs(urls, into: cat)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 2)
        let origLoaded = await cat.loadEdits(photoID: orig.id).0
        let copyLoaded = await cat.loadEdits(photoID: copyID).0
        XCTAssertEqual(origLoaded.bw_enabled, 0)
        XCTAssertEqual(copyLoaded.bw_enabled, 1)
        XCTAssertEqual(copyLoaded.exposure, 0.75, accuracy: 0.001)

        // 3. XMP Sidecar write/read round-trip
        var xmpOut = pc_edit_params_t.makeDefault()
        xmpOut.exposure = 1.35
        xmpOut.contrast = 22
        xmpOut.saturation = -15
        xmpOut.crop_x = 0.1; xmpOut.crop_y = 0.1; xmpOut.crop_w = 0.8; xmpOut.crop_h = 0.8
        XCTAssertEqual(pc_xmp_write_sidecar(urls[0].path, &xmpOut, 4, 1, 1, 1, 37.7749, -122.4194), PC_OK)

        var xmpIn = pc_edit_params_t.makeDefault()
        var r: Int32 = 0, fl: Int32 = 0, fav: Int32 = 0, hgps: Int32 = 0
        var lat: Double = 0, lon: Double = 0
        XCTAssertEqual(pc_xmp_read_sidecar(urls[0].path, &xmpIn, &r, &fl, &fav, &hgps, &lat, &lon), PC_OK)
        XCTAssertEqual(r, 4)
        XCTAssertEqual(fl, 1)
        XCTAssertEqual(fav, 1)
        XCTAssertEqual(xmpIn.exposure, 1.35, accuracy: 0.001)
        XCTAssertEqual(xmpIn.crop_w, 0.8, accuracy: 0.001)
        XCTAssertEqual(hgps, 1)
        XCTAssertEqual(lat, 37.7749, accuracy: 0.001)

        // 4. Built-in Lens Profile matching + PTLens application
        var prof = pc_lens_profile_t()
        XCTAssertEqual(pc_lens_match_profile("Sony", "ILCE-7CR", "FE 24-70mm F2.8 GM II", 35, &prof), PC_OK)
        XCTAssertEqual(prof.found, 1)
        var lensParams = pc_edit_params_t.makeDefault()
        lensParams.optics_auto_profile = 1
        lensParams.optics_profile_a = prof.a
        lensParams.optics_profile_b = prof.b
        lensParams.optics_profile_c = prof.c
        lensParams.optics_profile_k1 = prof.k1
        lensParams.optics_profile_k2 = prof.k2
        XCTAssertEqual(pc_lens_apply_in_place(hdrImg.ptr, &lensParams), PC_OK)
    }

    func testDepthLensBlurGenEraseAIDenoiseAndSuperResONNX() throws {
        let modelsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models").path
        _ = pc_ai_init(modelsDir)

        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(128, 128, &imgPtr), PC_OK)
        let img = ManagedImage(try XCTUnwrap(imgPtr))
        for y in 0..<128 {
            for x in 0..<128 {
                let idx = (y * 128 + x) * 4
                let v = Float(x % 16 < 8 ? 0.35 : 0.65)
                img.ptr.pointee.pixels[idx + 0] = v
                img.ptr.pointee.pixels[idx + 1] = Float(y) / 127.0 * 0.7
                img.ptr.pointee.pixels[idx + 2] = 0.45
                img.ptr.pointee.pixels[idx + 3] = 1.0
            }
        }

        // 1. Depth Anything V2 Small ONNX
        if pc_ai_has_depth_model() != 0 {
            var depth = [Float](repeating: 0, count: 64 * 64)
            let dst = pc_ai_predict_depth(img.ptr, &depth, 64, 64)
            XCTAssertEqual(dst, PC_OK, "Depth Anything V2 failed with status \(dst)")
            let mn = depth.min() ?? 0
            let mx = depth.max() ?? 0
            print("[DepthAnythingV2] min=\(mn) max=\(mx)")
            XCTAssertGreaterThan(mx - mn, 0.01)
        }

        // 2. Real-ESRGAN Super Resolution ONNX (2x exact dimensions)
        if pc_ai_has_superres_model() != 0 {
            let up2 = try XCTUnwrap(img.superResolution(scale: 2))
            XCTAssertEqual(up2.width, 256)
            XCTAssertEqual(up2.height, 256)
            print("[RealESRGAN] 128x128 -> \(up2.width)x\(up2.height)")
        }

        // 3. SCUNet-PSNR AI Denoise ONNX
        if pc_ai_has_denoise_model() != 0 {
            var noisyPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_image_create(128, 128, &noisyPtr), PC_OK)
            let noisy = ManagedImage(try XCTUnwrap(noisyPtr))
            for i in 0..<(128 * 128) {
                let n = Float(((i * 1103515245 + 12345) >> 16) & 255) / 255.0 - 0.5
                noisy.ptr.pointee.pixels[i * 4 + 0] = max(0, min(1, 0.5 + n * 0.25))
                noisy.ptr.pointee.pixels[i * 4 + 1] = max(0, min(1, 0.5 + n * 0.25))
                noisy.ptr.pointee.pixels[i * 4 + 2] = max(0, min(1, 0.5 + n * 0.25))
                noisy.ptr.pointee.pixels[i * 4 + 3] = 1.0
            }
            var denPtr: UnsafeMutablePointer<pc_image_t>?
            let dst = pc_ai_denoise_neural(noisy.ptr, 1.0, &denPtr)
            XCTAssertEqual(dst, PC_OK, "SCUNet denoise failed with status \(dst)")
            if let d = denPtr {
                let den = ManagedImage(d)
                var vNoisy: Float = 0, vDen: Float = 0
                for i in 0..<(128 * 128) {
                    let a = noisy.ptr.pointee.pixels[i * 4] - 0.5
                    let b = den.ptr.pointee.pixels[i * 4] - 0.5
                    vNoisy += a * a; vDen += b * b
                }
                print("[SCUNet] var noisy=\(vNoisy / 16384) denoised=\(vDen / 16384)")
                XCTAssertLessThan(vDen, vNoisy)
            }
        }

        // 4. LaMa ONNX GenErase
        if pc_ai_has_lama_model() != 0 {
            let S = 512, plane = S * S
            var rgb = [UInt8](repeating: 110, count: plane * 3)
            var msk = [UInt8](repeating: 0, count: plane)
            var out = [UInt8](repeating: 0, count: plane * 3)
            for y in 236..<276 {
                for x in 236..<276 {
                    let i = y * S + x
                    rgb[i] = 250; rgb[plane + i] = 250; rgb[2 * plane + i] = 250
                    msk[i] = 255
                }
            }
            let lst = pc_ai_inpaint_lama_rgb8(&rgb, &msk, Int32(S), Int32(S), &out)
            XCTAssertEqual(lst, PC_OK, "LaMa inpaint failed with status \(lst)")
            let centerVal = out[256 * S + 256]
            print("[LaMa] center 250 -> \(centerVal)")
            XCTAssertLessThan(centerVal, 180)
        }
    }

    @MainActor
    func testColorSchemeAndSettings() {
        let defaults = UserDefaults.standard
        let previousStored = defaults.object(forKey: PCThemeStore.userDefaultsKey)
        let previousScheme = PCThemeStore.shared.scheme
        defer {
            PCThemeStore.shared.select(previousScheme, persist: false)
            if let previousStored {
                defaults.set(previousStored, forKey: PCThemeStore.userDefaultsKey)
            } else {
                defaults.removeObject(forKey: PCThemeStore.userDefaultsKey)
            }
        }

        let schemes = PCColorScheme.allCases
        XCTAssertEqual(schemes.count, 4)
        XCTAssertEqual(Set(schemes.map(\.displayName)).count, 4)
        XCTAssertEqual(Set(schemes.map(\.palette.canvasRGB.0)).count, 4)
        XCTAssertEqual(Set(schemes.map(\.palette.accentWarmRGB.0)).count, 4)
        XCTAssertEqual(schemes.map(\.palette.accentForegroundIsWhite), [false, true, true, false])

        let (state, _, _, _) = makeIsolatedAppState(subpath: "theme-test")

        XCTAssertFalse(state.showSettingsPopover)
        state.showSettingsPopover.toggle()
        XCTAssertTrue(state.showSettingsPopover)
        state.showSettingsPopover.toggle()
        XCTAssertFalse(state.showSettingsPopover)

        for scheme in schemes {
            state.setColorScheme(scheme)
            XCTAssertEqual(state.colorScheme, scheme)
            XCTAssertEqual(PCThemeStore.shared.scheme, scheme)
            XCTAssertEqual(PCThemeStore.shared.palette, scheme.palette)
            XCTAssertEqual(PCTheme.accentWarm, scheme.palette.accentWarm)
            XCTAssertEqual(PCTheme.accentForeground, scheme.palette.accentForeground)
            XCTAssertEqual(defaults.string(forKey: PCThemeStore.userDefaultsKey), scheme.rawValue)
        }
    }

    // MARK: - 19. Docs Screenshot Generator (env-gated, skipped in normal tests & CI)

    @MainActor
    func testGenerateDocsScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["PHOTOCAT_GENERATE_SCREENSHOTS"] == "1" else {
            throw XCTSkip("Set PHOTOCAT_GENERATE_SCREENSHOTS=1 to regenerate docs screenshots")
        }
        guard let demoDir = ProcessInfo.processInfo.environment["PHOTOCAT_DEMO_DIR"], !demoDir.isEmpty else {
            throw XCTSkip("PHOTOCAT_DEMO_DIR not set")
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let docsImgDir = repoRoot.appendingPathComponent("docs/images", isDirectory: true)
        try FileManager.default.createDirectory(at: docsImgDir, withIntermediateDirectories: true)

        let modelsDir = repoRoot.appendingPathComponent("Resources/Models").path
        if FileManager.default.fileExists(atPath: modelsDir) {
            _ = pc_ai_init(modelsDir)
        }

        let demoNames = ["alpine_sunrise.jpg", "portrait_golden.jpg", "tokyo_rain.jpg", "coastal_lighthouse.jpg"]
        let demoURLs = demoNames.map { URL(fileURLWithPath: demoDir).appendingPathComponent($0) }
        for u in demoURLs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: u.path), "Missing demo image: \(u.path)")
        }

        // Load into isolated temp catalog (never touches real user catalog)
        let (state, cat, _, _) = makeIsolatedAppState(subpath: "docs-screenshots")
        _ = await importURLs(demoURLs, into: cat)
        await state.refreshCatalog()
        XCTAssertEqual(state.photos.count, 4)

        let byName = Dictionary(uniqueKeysWithValues: state.photos.map { ($0.filename, $0) })
        if let alpine = byName["alpine_sunrise.jpg"] {
            cat.setRating(photoID: alpine.id, rating: 5)
            cat.setFlag(photoID: alpine.id, flag: Int(PC_FLAG_PICKED))
            cat.setFavorite(photoID: alpine.id, isFavorite: true)
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_ENHANCE | PC_TOOL_LANDSCAPE | PC_TOOL_CALIBRATION | PC_TOOL_MASKS)
            p.exposure = 0.28
            p.contrast = 16
            p.highlights = -28
            p.shadows = 32
            p.accent = 24
            p.golden_hour = 26
            p.dehaze = 12
            p.cal_blue_hue = -12
            p.cal_red_sat = 14
            var m = pc_mask_layer_t()
            m.id = 101; m.enabled = 1; m.type = Int32(PC_MASK_RADIAL)
            m.opacity = 100; m.feather = 45; m.x0 = 0.50; m.y0 = 0.36; m.rx = 0.42; m.ry = 0.32
            m.exposure = 0.22; m.temperature = 14
            p.addMaskLayer(m)
            cat.saveEdits(photoID: alpine.id, params: p, presetID: 0, presetAmount: 1.0)
        }
        if let portrait = byName["portrait_golden.jpg"] {
            cat.setRating(photoID: portrait.id, rating: 5)
            cat.setFlag(photoID: portrait.id, flag: Int(PC_FLAG_PICKED))
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_LENS_BLUR)
            p.exposure = 0.15; p.shadows = 18; p.lens_blur_amount = 42; p.lens_blur_focus_range = 28
            cat.saveEdits(photoID: portrait.id, params: p, presetID: 0, presetAmount: 1.0)
        }
        if let tokyo = byName["tokyo_rain.jpg"] {
            cat.setRating(photoID: tokyo.id, rating: 4)
            cat.setFlag(photoID: tokyo.id, flag: Int(PC_FLAG_PICKED))
        }
        if let lighthouse = byName["coastal_lighthouse.jpg"] {
            cat.setRating(photoID: lighthouse.id, rating: 4)
            if let copyID = await cat.createVirtualCopy(photoID: lighthouse.id, copyName: "B&W Edit") {
                var bp = pc_edit_params_t.makeDefault()
                bp.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_BW | PC_TOOL_STRUCTURE)
                bp.bw_enabled = 1; bp.contrast = 26; bp.structure_amount = 22
                cat.saveEdits(photoID: copyID, params: bp, presetID: 0, presetAmount: 1.0)
            }
        }
        cat.waitForPendingWrites()
        await state.refreshCatalog()
        await state.refreshPresets()

        // Single live offscreen window so ThumbnailCache & SwiftUI views share state and settle cleanly
        let _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let size = CGSize(width: 1440, height: 900)
        let rootView = MainContentView()
            .environmentObject(state)
            .environmentObject(state.thumbStore)
            .environmentObject(state.shortcutHints)
            .preferredColorScheme(.dark)
            .frame(width: size.width, height: size.height)
            .background(PCTheme.canvasBg)
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.wantsLayer = true
        let win = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.backgroundColor = NSColor(PCTheme.canvasBg)
        win.contentView = hosting
        win.orderFrontRegardless()

        func captureCurrentWindow(to outURL: URL) throws {
            for _ in 0..<24 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                hosting.layoutSubtreeIfNeeded()
            }
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try png.write(to: outURL)
                    return
                }
            }
            XCTFail("Failed to capture \(outURL.lastPathComponent)")
        }

        // Warm thumbnails in catalog view first, then capture both views cleanly
        state.mode = .catalog
        state.showSidebar = true
        if let alpine = state.photos.first(where: { $0.filename == "alpine_sunrise.jpg" }) {
            state.selectPhoto(alpine, openIn: .catalog)
        }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        try captureCurrentWindow(to: docsImgDir.appendingPathComponent("catalog-grid.png"))

        // Switch SAME live window to Edit Studio (filmstrip & preset thumbs already warm!)
        if let alpine = state.photos.first(where: { $0.filename == "alpine_sunrise.jpg" }) {
            state.selectPhoto(alpine, openIn: .edit)
            state.showSidebar = false
        }
        try await Task.sleep(nanoseconds: 2_500_000_000)
        try captureCurrentWindow(to: docsImgDir.appendingPathComponent("edit-studio.png"))

        // Re-capture catalog grid now that inspector preview & thumbs are 100% warm
        state.mode = .catalog
        state.showSidebar = true
        try await Task.sleep(nanoseconds: 1_000_000_000)
        try captureCurrentWindow(to: docsImgDir.appendingPathComponent("catalog-grid.png"))

        win.orderOut(nil)
        win.contentView = nil

        // 3. Real C11 / ONNX Pipeline 2x2 Showcase Composite
        let cw = 1600, ch = 1000
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("CGContext nil")
            return
        }
        ctx.setFillColor(red: 0.065, green: 0.068, blue: 0.078, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: cw, height: ch))

        func drawCard(img: CGImage, rect: CGRect, title: String, subtitle: String) {
            ctx.saveGState()
            let bgPath = CGPath(roundedRect: rect, cornerWidth: 16, cornerHeight: 16, transform: nil)
            ctx.addPath(bgPath)
            ctx.setFillColor(red: 0.11, green: 0.115, blue: 0.13, alpha: 1.0)
            ctx.fillPath()
            ctx.addPath(bgPath)
            ctx.clip()

            let imgRect = CGRect(x: rect.minX, y: rect.minY + 52, width: rect.width, height: rect.height - 52)
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let scale = max(imgRect.width / iw, imgRect.height / ih)
            let dw = iw * scale, dh = ih * scale
            let drawRect = CGRect(x: imgRect.midX - dw / 2, y: imgRect.midY - dh / 2, width: dw, height: dh)
            ctx.saveGState()
            ctx.clip(to: imgRect)
            ctx.draw(img, in: drawRect)
            ctx.restoreGState()

            // Title bar text using NSGraphicsContext
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: NSColor(white: 0.95, alpha: 1.0)
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .regular),
                .foregroundColor: NSColor(red: 0.91, green: 0.66, blue: 0.29, alpha: 0.95)
            ]
            (title as NSString).draw(at: NSPoint(x: rect.minX + 18, y: rect.minY + 26), withAttributes: titleAttrs)
            (subtitle as NSString).draw(at: NSPoint(x: rect.minX + 18, y: rect.minY + 10), withAttributes: subAttrs)
            NSGraphicsContext.restoreGraphicsState()

            ctx.restoreGState()
            ctx.addPath(bgPath)
            ctx.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.10)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }

        let pad: CGFloat = 24
        let cardW = (CGFloat(cw) - pad * 3) / 2
        let cardH = (CGFloat(ch) - pad * 3) / 2
        let rTL = CGRect(x: pad, y: pad * 2 + cardH, width: cardW, height: cardH)
        let rTR = CGRect(x: pad * 2 + cardW, y: pad * 2 + cardH, width: cardW, height: cardH)
        let rBL = CGRect(x: pad, y: pad, width: cardW, height: cardH)
        let rBR = CGRect(x: pad * 2 + cardW, y: pad, width: cardW, height: cardH)

        // Card 1: Before / After Split on alpine_sunrise.jpg
        if let src = ManagedImage.load(path: demoURLs[0].path, maxDim: 1024, halfSizeRaw: false) {
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_ENHANCE | PC_TOOL_LANDSCAPE | PC_TOOL_CALIBRATION)
            p.exposure = 0.35; p.contrast = 20; p.highlights = -35; p.shadows = 38
            p.accent = 30; p.golden_hour = 38; p.dehaze = 14; p.cal_blue_hue = -18; p.cal_red_sat = 20
            if let proc = src.process(params: p, applyCrop: false),
               let beforeCG = src.toCGImage(), let afterCG = proc.toCGImage() {
                let w = beforeCG.width, h = beforeCG.height
                if let sc = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    sc.draw(beforeCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                    sc.saveGState()
                    sc.clip(to: CGRect(x: w / 2, y: 0, width: w / 2, height: h))
                    sc.draw(afterCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                    sc.restoreGState()
                    sc.setStrokeColor(red: 0.91, green: 0.66, blue: 0.29, alpha: 1.0)
                    sc.setLineWidth(4)
                    sc.move(to: CGPoint(x: w / 2, y: 0))
                    sc.addLine(to: CGPoint(x: w / 2, y: h))
                    sc.strokePath()
                    if let comp = sc.makeImage() {
                        drawCard(img: comp, rect: rTL, title: "Before / After · Non-Destructive Pipeline", subtitle: "Develop + Enhance + Golden Hour + Camera Calibration")
                    }
                }
            }
        }

        // Card 2: AI Depth Bokeh + Depth Map Inset on portrait_golden.jpg
        if let src = ManagedImage.load(path: demoURLs[1].path, maxDim: 1024, halfSizeRaw: false) {
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_LENS_BLUR)
            p.lens_blur_amount = 72; p.lens_blur_focus_x = 0.5; p.lens_blur_focus_y = 0.38
            p.lens_blur_focus_range = 24; p.lens_blur_bokeh_boost = 45
            let rendered = src.process(params: p, applyCrop: false) ?? src
            if let mainCG = rendered.toCGImage() {
                let w = mainCG.width, h = mainCG.height
                if let sc = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    sc.draw(mainCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                    if pc_ai_has_depth_model() != 0 {
                        let dw = 240, dh = Int((Float(dw) * Float(h) / Float(w)).rounded())
                        var depth = [Float](repeating: 0, count: dw * dh)
                        if pc_ai_predict_depth(src.ptr, &depth, Int32(dw), Int32(dh)) == PC_OK {
                            var rgba = [UInt8](repeating: 255, count: dw * dh * 4)
                            for i in 0..<(dw * dh) {
                                let v = min(1, max(0, depth[i]))
                                rgba[i * 4 + 0] = UInt8((min(1, v * 1.45) * 255).rounded())
                                rgba[i * 4 + 1] = UInt8((sin(v * Float.pi) * 220).rounded())
                                rgba[i * 4 + 2] = UInt8(((1.0 - v * 0.85) * 255).rounded())
                            }
                            if let dprov = CGDataProvider(data: Data(rgba) as CFData),
                               let dcg = CGImage(width: dw, height: dh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: dw * 4, space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: dprov, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                                let ir = CGRect(x: CGFloat(w - dw - 24), y: 24, width: CGFloat(dw), height: CGFloat(dh))
                                sc.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.6)
                                sc.fill(ir.insetBy(dx: -4, dy: -4))
                                sc.draw(dcg, in: ir)
                                sc.setStrokeColor(red: 0.91, green: 0.66, blue: 0.29, alpha: 0.9)
                                sc.setLineWidth(2)
                                sc.stroke(ir)
                            }
                        }
                    }
                    if let comp = sc.makeImage() {
                        drawCard(img: comp, rect: rTR, title: "AI Lens Blur & Depth Map", subtitle: "Depth Anything V2 Small ONNX · golden-angle bokeh")
                    }
                }
            }
        }

        // Card 3: Local Masking Engine + Red Overlay on coastal_lighthouse.jpg
        if let src = ManagedImage.load(path: demoURLs[3].path, maxDim: 1024, halfSizeRaw: false) {
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_MASKS)
            var m = pc_mask_layer_t()
            m.id = 201; m.enabled = 1; m.type = Int32(PC_MASK_RADIAL)
            m.opacity = 100; m.feather = 40; m.x0 = 0.67; m.y0 = 0.30; m.rx = 0.24; m.ry = 0.30
            m.exposure = 0.55; m.temperature = 18
            p.addMaskLayer(m)
            let proc = src.process(params: p, applyCrop: false) ?? src
            if let baseCG = proc.toCGImage() {
                let w = baseCG.width, h = baseCG.height
                if let sc = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    sc.draw(baseCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                    var ovPtr: UnsafeMutablePointer<pc_rgba8_t>?
                    if pc_mask_render_overlay(src.ptr, &p, 0, &ovPtr) == PC_OK, let ov = ovPtr {
                        let bytes = Data(bytes: ov.pointee.pixels, count: Int(ov.pointee.width * ov.pointee.height * 4))
                        let ow = Int(ov.pointee.width), oh = Int(ov.pointee.height)
                        pc_rgba8_free(ov)
                        if let oprov = CGDataProvider(data: bytes as CFData),
                           let ocg = CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4, space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: oprov, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                            sc.draw(ocg, in: CGRect(x: 0, y: 0, width: w, height: h))
                        }
                    }
                    if let comp = sc.makeImage() {
                        drawCard(img: comp, rect: rBL, title: "Local Masking Engine", subtitle: "Radial + Linear + Range + AI Subject · live red overlay")
                    }
                }
            }
        }

        // Card 4: Point Color + BT.709 Vectorscope Inset on tokyo_rain.jpg
        if let src = ManagedImage.load(path: demoURLs[2].path, maxDim: 1024, halfSizeRaw: false) {
            var p = pc_edit_params_t.makeDefault()
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP | PC_TOOL_POINT_COLOR)
            p.contrast = 14
            var slot = pc_point_color_t()
            slot.enabled = 1; slot.src_h = 190; slot.src_s = 0.7; slot.src_l = 0.55; slot.range = 55; slot.shift_h = -22; slot.shift_s = 25
            p.setPointColor(slot, at: 0)
            let proc = src.process(params: p, applyCrop: false) ?? src
            if let mainCG = proc.toCGImage() {
                let w = mainCG.width, h = mainCG.height
                if let sc = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    sc.draw(mainCG, in: CGRect(x: 0, y: 0, width: w, height: h))
                    let scopeData = proc.computeVectorscope()
                    let vs = 216
                    let sr = CGRect(x: CGFloat(w - vs - 24), y: 24, width: CGFloat(vs), height: CGFloat(vs))
                    sc.setFillColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 0.86)
                    sc.fillEllipse(in: sr)
                    sc.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.22)
                    sc.setLineWidth(1.5)
                    sc.strokeEllipse(in: sr)
                    // 123 deg skin I-line
                    let rad = CGFloat(123.0 * .pi / 180.0)
                    sc.setStrokeColor(red: 0.91, green: 0.66, blue: 0.29, alpha: 0.6)
                    sc.move(to: CGPoint(x: sr.midX, y: sr.midY))
                    sc.addLine(to: CGPoint(x: sr.midX + cos(rad) * sr.width * 0.48, y: sr.midY + sin(rad) * sr.height * 0.48))
                    sc.strokePath()
                    // Plot chroma bins (boosted log curve so neon clusters read cleanly)
                    let maxC = max(1, Float(scopeData.maxCount))
                    for gy in 0..<64 {
                        for gx in 0..<64 {
                            let c = scopeData.grid[gy * 64 + gx]
                            if c == 0 { continue }
                            let inten = min(1.0, pow(Float(c) / maxC, 0.22) * 1.45)
                            let fx = CGFloat(gx) / 63.0
                            let fy = CGFloat(gy) / 63.0
                            let px = sr.minX + 10 + fx * (sr.width - 20)
                            let py = sr.minY + 10 + (1.0 - fy) * (sr.height - 20)
                            let cb = Float(fx - 0.5) * 2.0
                            let cr = Float((1.0 - fy) - 0.5) * 2.0
                            let r = min(1, max(0.22, 0.62 + 1.4 * cr))
                            let g = min(1, max(0.22, 0.62 - 0.34 * cb - 0.71 * cr))
                            let b = min(1, max(0.22, 0.62 + 1.77 * cb))
                            sc.setFillColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(inten))
                            sc.fill(CGRect(x: px - 2.2, y: py - 2.2, width: 4.4, height: 4.4))
                        }
                    }
                    if let comp = sc.makeImage() {
                        drawCard(img: comp, rect: rBR, title: "Point Color & BT.709 Vectorscope", subtitle: "4 selective HSL slots + 123° skin tone I-line")
                    }
                }
            }
        }

        if let outCG = ctx.makeImage() {
            let rep = NSBitmapImageRep(cgImage: outCG)
            if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.90]) {
                try data.write(to: docsImgDir.appendingPathComponent("pipeline-showcase.jpg"))
            }
        }
    }

    @MainActor
    func testPresetPreviewsNeverUseStalePreviousPhotoProxy() async throws {
        func writeSolidJPEG(_ url: URL, r: Float, g: Float, b: Float) throws {
            var ptr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_image_create(128, 96, &ptr), PC_OK)
            let img = ManagedImage(try XCTUnwrap(ptr))
            for i in 0..<(128 * 96) {
                img.ptr.pointee.pixels[i * 4 + 0] = r
                img.ptr.pointee.pixels[i * 4 + 1] = g
                img.ptr.pointee.pixels[i * 4 + 2] = b
                img.ptr.pointee.pixels[i * 4 + 3] = 1.0
            }
            let opts = pc_export_options_t(
                format: Int32(PC_EXPORT_JPEG), quality: 95, bit_depth: 8,
                resize_mode: Int32(PC_RESIZE_NONE), resize_value: 0, color_space: Int32(PC_CS_SRGB)
            )
            XCTAssertEqual(img.export(to: url.path, options: opts), PC_OK)
        }

        func meanRGB(_ cg: CGImage) -> (Float, Float, Float) {
            var buf = [UInt8](repeating: 0, count: 4)
            let cs = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &buf, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return (0, 0, 0) }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return (Float(buf[0]) / 255.0, Float(buf[1]) / 255.0, Float(buf[2]) / 255.0)
        }

        let dir = tempDir.appendingPathComponent("stale-presets", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let redURL = dir.appendingPathComponent("01_red.jpg")
        let blueURL = dir.appendingPathComponent("02_blue.jpg")
        try writeSolidJPEG(redURL, r: 0.90, g: 0.12, b: 0.10)
        try writeSolidJPEG(blueURL, r: 0.10, g: 0.25, b: 0.92)

        let (state, cat, _, _) = makeIsolatedAppState(subpath: "stale-presets-cat")
        _ = await importURLs([redURL, blueURL], into: cat)
        await state.refreshCatalog()
        await state.refreshPresets()
        guard let redPhoto = state.photos.first(where: { $0.filename == "01_red.jpg" }),
              let bluePhoto = state.photos.first(where: { $0.filename == "02_blue.jpg" }),
              let firstPreset = state.presets.first(where: { $0.params.bw_enabled == 0 }) else {
            XCTFail("Missing test photos or presets")
            return
        }

        // Load red photo and populate preset previews
        state.selectPhoto(redPhoto, openIn: .edit)
        let gotRed = await waitUntil(timeout: 8) { state.thumbStore.presetPreviews[firstPreset.id] != nil }
        XCTAssertTrue(gotRed)
        let redRGB = meanRGB(try XCTUnwrap(state.thumbStore.presetPreviews[firstPreset.id]))
        XCTAssertGreaterThan(redRGB.0, redRGB.2, "Red photo preset preview should be red-dominant")

        // Switch to blue photo and immediately trigger preview generation before load finishes
        state.selectPhoto(bluePhoto, openIn: .edit)
        state.generatePresetPreviewsIfNeeded()
        XCTAssertTrue(state.thumbStore.presetPreviews.isEmpty, "Stale previous photo previews must not repopulate during load")

        let gotBlue = await waitUntil(timeout: 8) { state.thumbStore.presetPreviews[firstPreset.id] != nil }
        XCTAssertTrue(gotBlue)
        let blueRGB = meanRGB(try XCTUnwrap(state.thumbStore.presetPreviews[firstPreset.id]))
        XCTAssertGreaterThan(blueRGB.2, blueRGB.0, "Blue photo preset preview must reflect blue photo, not stale red photo")
    }
}
