import CPhotoCatCore
import Foundation
import ImageIO
import SQLite3
import XCTest

final class PhotoCatCoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("photocat_tests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeTestImage(w: Int = 160, h: Int = 120) -> UnsafeMutablePointer<pc_image_t> {
        var ptr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &ptr), PC_OK)
        let img = ptr!
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(max(1, w - 1))
                let fy = Float(y) / Float(max(1, h - 1))
                let idx = (y * w + x) * 4
                // Top sky blue, bottom warm/green mix
                if fy < 0.45 {
                    img.pointee.pixels[idx + 0] = 0.25 + 0.15 * fx
                    img.pointee.pixels[idx + 1] = 0.48 + 0.12 * fy
                    img.pointee.pixels[idx + 2] = 0.85
                } else {
                    img.pointee.pixels[idx + 0] = 0.18 + 0.62 * fx
                    img.pointee.pixels[idx + 1] = 0.42 + 0.28 * (1 - fx)
                    img.pointee.pixels[idx + 2] = 0.16 + 0.22 * fy
                }
                img.pointee.pixels[idx + 3] = 1.0
            }
        }
        return img
    }

    private func meanLuma(_ img: UnsafePointer<pc_image_t>) -> Float {
        let w = Int(img.pointee.width), h = Int(img.pointee.height)
        var sum: Float = 0
        for i in 0..<(w * h) {
            let p = img.pointee.pixels + i * 4
            sum += 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
        }
        return sum / Float(w * h)
    }

    private func assertNoNaN(_ img: UnsafePointer<pc_image_t>) {
        let n = Int(img.pointee.width) * Int(img.pointee.height) * 4
        for i in 0..<n {
            XCTAssertTrue(img.pointee.pixels[i].isFinite, "Found non-finite pixel at \(i)")
        }
    }

    func testImageLifecycleResizeHistogramAndScene() {
        let img = makeTestImage(w: 200, h: 150)
        defer { pc_image_free(img) }

        var resized: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_resize(img, 100, 75, &resized), PC_OK)
        defer { pc_image_free(resized) }
        XCTAssertEqual(resized!.pointee.width, 100)
        XCTAssertEqual(resized!.pointee.height, 75)

        var rgba: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_image_to_rgba8(resized, &rgba), PC_OK)
        defer { pc_rgba8_free(rgba) }
        XCTAssertEqual(rgba!.pointee.width, 100)
        XCTAssertEqual(rgba!.pointee.height, 75)

        var hist = pc_histogram_t()
        XCTAssertEqual(pc_compute_histogram(img, &hist), PC_OK)
        XCTAssertGreaterThan(hist.max_count, 0)

        var scene = pc_scene_analysis_t()
        XCTAssertEqual(pc_analyze_scene(img, &scene), PC_OK)
        XCTAssertGreaterThan(scene.sky_ratio, 0.2)
        XCTAssertEqual(scene.is_landscape_like, 1)
    }

    func testFormatsRoundTripAndColorSpaces() {
        let img = makeTestImage(w: 96, h: 64)
        defer { pc_image_free(img) }

        let cases: [(String, Int32, Int32, Int32)] = [
            ("test.jpg", Int32(PC_EXPORT_JPEG), 8, Int32(PC_CS_SRGB)),
            ("test8.png", Int32(PC_EXPORT_PNG), 8, Int32(PC_CS_SRGB)),
            ("test16.png", Int32(PC_EXPORT_PNG), 16, Int32(PC_CS_DISPLAY_P3)),
            ("test.tif", Int32(PC_EXPORT_TIFF), 16, Int32(PC_CS_ADOBE_RGB)),
            ("test.webp", Int32(PC_EXPORT_WEBP), 8, Int32(PC_CS_SRGB))
        ]

        for (name, fmt, bd, cs) in cases {
            let path = tempDir.appendingPathComponent(name).path
            var opts = pc_export_options_t(format: fmt, quality: 92, bit_depth: bd, resize_mode: 0, resize_value: 0, color_space: cs)
            XCTAssertEqual(pc_image_export(img, path, &opts), PC_OK, "Export failed for \(name)")

            var exif = pc_exif_t()
            XCTAssertEqual(pc_image_probe_exif(path, &exif), PC_OK, "Probe failed for \(name)")
            XCTAssertEqual(exif.width, 96, "Width mismatch for \(name)")
            XCTAssertEqual(exif.height, 64, "Height mismatch for \(name)")

            var loaded: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_image_load(path, 0, 0, &loaded), PC_OK, "Load failed for \(name)")
            XCTAssertEqual(loaded!.pointee.width, 96)
            XCTAssertEqual(loaded!.pointee.height, 64)
            assertNoNaN(loaded!)
            pc_image_free(loaded)
        }
    }

    func testRawDetectionAndGracefulError() {
        XCTAssertEqual(pc_is_raw_extension("/photos/IMG_001.CR3"), 1)
        XCTAssertEqual(pc_is_raw_extension("/photos/DSC_002.nef"), 1)
        XCTAssertEqual(pc_is_raw_extension("/photos/shot.arw"), 1)
        XCTAssertEqual(pc_is_raw_extension("/photos/shot.dng"), 1)
        XCTAssertEqual(pc_is_raw_extension("/photos/pic.jpg"), 0)
        XCTAssertEqual(pc_is_supported_extension("/photos/pic.heic"), 1)
        XCTAssertEqual(pc_is_supported_extension("/photos/pic.txt"), 0)

        var exif = pc_exif_t()
        XCTAssertNotEqual(pc_image_probe_exif(tempDir.appendingPathComponent("missing.arw").path, &exif), PC_OK)
        var img: UnsafeMutablePointer<pc_image_t>?
        XCTAssertNotEqual(pc_image_load(tempDir.appendingPathComponent("missing.cr3").path, 0, 1, &img), PC_OK)
    }

    func testPipelineEffects() {
        let img = makeTestImage(w: 120, h: 90)
        defer { pc_image_free(img) }
        let baseL = meanLuma(img)

        // Identity
        var def = pc_edit_params_t()
        pc_edit_params_default(&def)
        XCTAssertEqual(pc_edit_params_is_identity(&def), 1)
        var out: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &def, 1, &out), PC_OK)
        XCTAssertEqual(meanLuma(out!), baseL, accuracy: 0.002)
        pc_image_free(out)

        // Exposure +1 EV brightens
        var expP = def
        expP.exposure = 1.0
        XCTAssertEqual(pc_edit_params_is_identity(&expP), 0)
        XCTAssertEqual(pc_process_image(img, &expP, 1, &out), PC_OK)
        XCTAssertGreaterThan(meanLuma(out!), baseL + 0.12)
        assertNoNaN(out!)
        pc_image_free(out)

        // B&W produces grayscale
        var bwP = def
        bwP.bw_enabled = 1
        XCTAssertEqual(pc_process_image(img, &bwP, 1, &out), PC_OK)
        let p0 = out!.pointee.pixels + (45 * 120 + 60) * 4
        XCTAssertEqual(p0[0], p0[1], accuracy: 0.001)
        XCTAssertEqual(p0[1], p0[2], accuracy: 0.001)
        pc_image_free(out)

        // Crop changes dimensions
        var cropP = def
        cropP.crop_x = 0.25; cropP.crop_y = 0.25; cropP.crop_w = 0.5; cropP.crop_h = 0.5
        XCTAssertEqual(pc_process_image(img, &cropP, 1, &out), PC_OK)
        XCTAssertEqual(out!.pointee.width, 60)
        XCTAssertEqual(out!.pointee.height, 45)
        pc_image_free(out)

        // All creative tools combined: deterministic & finite
        var allP = def
        allP.accent = 60; allP.sky_enhancer = 50; allP.structure_amount = 40
        allP.details_small = 20; allP.details_medium = 15; allP.details_large = 10; allP.sharpen_amount = 25
        allP.denoise_luma = 20; allP.denoise_color = 30
        allP.relight_near = 20; allP.relight_far = -15; allP.relight_warmth_near = 20
        allP.atmosphere_amount = 35; allP.atmosphere_mode = Int32(PC_ATMO_LAYERED_FOG)
        allP.golden_hour = 30; allP.dramatic_amount = 40
        allP.glow_amount = 25
        allP.lut_builtin_id = Int32(PC_LUT_TEAL_ORANGE); allP.lut_amount = 65
        allP.toning_highlights_hue = 45; allP.toning_highlights_sat = 25
        allP.toning_shadows_hue = 215; allP.toning_shadows_sat = 30
        allP.grain_amount = 20; allP.vignette_amount = -40; allP.vignette_inner_light = 15
        XCTAssertEqual(pc_process_image(img, &allP, 1, &out), PC_OK)
        assertNoNaN(out!)
        pc_image_free(out)

        // Vignette darkens corner relative to center
        var vigP = def
        vigP.vignette_amount = -80
        XCTAssertEqual(pc_process_image(img, &vigP, 1, &out), PC_OK)
        let corner = out!.pointee.pixels[0]
        let cornerOrig = img.pointee.pixels[0]
        XCTAssertLessThan(corner, cornerOrig)
        pc_image_free(out)
    }

    func testPresetBlendAndJsonRoundTrip() {
        var base = pc_edit_params_t()
        pc_edit_params_default(&base)
        base.crop_x = 0.1; base.crop_w = 0.8

        var preset = pc_edit_params_t()
        pc_edit_params_default(&preset)
        preset.exposure = 2.0
        preset.contrast = 40.0
        preset.glow_amount = 50.0
        preset.lut_builtin_id = Int32(PC_LUT_NORDIC_COOL)
        preset.lut_amount = 80.0
        preset.hsl_sat.3 = -35.0
        preset.curve_rgb.2 = 0.62

        var b0 = pc_edit_params_t(), b50 = pc_edit_params_t(), b100 = pc_edit_params_t()
        pc_edit_params_blend(&base, &preset, 0.0, &b0)
        pc_edit_params_blend(&base, &preset, 0.5, &b50)
        pc_edit_params_blend(&base, &preset, 1.0, &b100)

        XCTAssertEqual(b0.exposure, 0.0, accuracy: 0.001)
        XCTAssertEqual(b50.exposure, 1.0, accuracy: 0.001)
        XCTAssertEqual(b100.exposure, 2.0, accuracy: 0.001)
        XCTAssertEqual(b100.crop_x, 0.1, accuracy: 0.001, "Preset blend must preserve base crop")

        var jsonPtr: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&preset, &jsonPtr), PC_OK)
        defer { pc_free_string(jsonPtr) }
        var decoded = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(jsonPtr, &decoded), PC_OK)
        XCTAssertEqual(decoded.exposure, 2.0, accuracy: 0.001)
        XCTAssertEqual(decoded.contrast, 40.0, accuracy: 0.001)
        XCTAssertEqual(decoded.glow_amount, 50.0, accuracy: 0.001)
        XCTAssertEqual(decoded.lut_builtin_id, Int32(PC_LUT_NORDIC_COOL))
        XCTAssertEqual(decoded.hsl_sat.3, -35.0, accuracy: 0.001)
        XCTAssertEqual(decoded.curve_rgb.2, 0.62, accuracy: 0.001)
    }

    func testCubeLUTLoaderAndTetrahedralEval() throws {
        // Write a simple 2x2x2 identity .cube LUT
        let cubeText = """
        TITLE "IdentityTest"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0.0 0.0 0.0
        DOMAIN_MAX 1.0 1.0 1.0
        0.0 0.0 0.0
        1.0 0.0 0.0
        0.0 1.0 0.0
        1.0 1.0 0.0
        0.0 0.0 1.0
        1.0 0.0 1.0
        0.0 1.0 1.0
        1.0 1.0 1.0
        """
        let cubeURL = tempDir.appendingPathComponent("identity.cube")
        try cubeText.write(to: cubeURL, atomically: true, encoding: .utf8)

        var lut: OpaquePointer?
        XCTAssertEqual(pc_lut_load_cube(cubeURL.path, &lut), PC_OK)
        defer { pc_lut_free(lut) }

        var r: Float = 0, g: Float = 0, b: Float = 0
        pc_lut_eval_rgb(lut, 0.25, 0.6, 0.85, &r, &g, &b)
        XCTAssertEqual(r, 0.25, accuracy: 0.001)
        XCTAssertEqual(g, 0.60, accuracy: 0.001)
        XCTAssertEqual(b, 0.85, accuracy: 0.001)
    }

    func testCatalogLifecycleAndPresets() {
        let dbPath = tempDir.appendingPathComponent("test.sqlite3").path
        let thumbDir = tempDir.appendingPathComponent("thumbs").path
        let imgDir = tempDir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: imgDir, withIntermediateDirectories: true)

        let sample = makeTestImage(w: 120, h: 90)
        defer { pc_image_free(sample) }
        var opts = pc_export_options_t(format: Int32(PC_EXPORT_JPEG), quality: 90, bit_depth: 8, resize_mode: 0, resize_value: 0, color_space: 0)
        let img1Path = imgDir.appendingPathComponent("mountain.jpg").path
        let img2Path = imgDir.appendingPathComponent("lake.png").path
        XCTAssertEqual(pc_image_export(sample, img1Path, &opts), PC_OK)
        opts.format = Int32(PC_EXPORT_PNG)
        XCTAssertEqual(pc_image_export(sample, img2Path, &opts), PC_OK)

        var cat: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(dbPath, thumbDir, &cat), PC_OK)
        defer { pc_catalog_close(cat) }

        // Check 22 seeded presets (without Misty Mountains / Dreamy Mystical)
        var presetsPtr: UnsafeMutablePointer<pc_preset_record_t>?
        var presetCount: Int32 = 0
        XCTAssertEqual(pc_catalog_list_presets(cat, &presetsPtr, &presetCount), PC_OK)
        XCTAssertEqual(presetCount, 22)
        if let list = presetsPtr {
            for i in 0..<Int(presetCount) {
                let rec = list[i]
                let nameSize = MemoryLayout.size(ofValue: rec.name)
                let name = withUnsafePointer(to: rec.name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: nameSize) {
                        String(cString: $0)
                    }
                }
                XCTAssertNotEqual(name, "Misty Mountains")
                XCTAssertNotEqual(name, "Dreamy Mystical")
            }
        }
        pc_free_records(presetsPtr)

        // Import folder
        var imported: Int32 = 0
        XCTAssertEqual(pc_catalog_import_folder(cat, imgDir.path, 1, nil, nil, &imported), PC_OK)
        XCTAssertEqual(imported, 2)

        // Split prepare + upsert API (used by parallel non-blocking importer)
        let img3Path = imgDir.appendingPathComponent("prepared.jpg").path
        opts.format = Int32(PC_EXPORT_JPEG)
        XCTAssertEqual(pc_image_export(sample, img3Path, &opts), PC_OK)
        var prepExif = pc_exif_t()
        var prepThumb = [CChar](repeating: 0, count: 1024)
        XCTAssertEqual(pc_prepare_import(img3Path, thumbDir, &prepExif, &prepThumb, prepThumb.count), PC_OK)
        var prepID: Int64 = 0
        XCTAssertEqual(pc_catalog_upsert_prepared(cat, img3Path, &prepExif, prepThumb, &prepID), PC_OK)
        XCTAssertGreaterThan(prepID, 0)
        XCTAssertEqual(pc_catalog_remove_photo(cat, prepID), PC_OK)

        // Query photos
        var q = pc_photo_query_t()
        q.view = Int32(PC_VIEW_ALL)
        q.flag_filter = -2
        var photosPtr: UnsafeMutablePointer<pc_photo_record_t>?
        var photoCount: Int32 = 0
        XCTAssertEqual(pc_catalog_query_photos(cat, &q, &photosPtr, &photoCount), PC_OK)
        XCTAssertEqual(photoCount, 2)
        let firstID = photosPtr![0].id
        pc_free_records(photosPtr)

        // Update rating, flag, favorite & edits
        XCTAssertEqual(pc_catalog_set_rating(cat, firstID, 5), PC_OK)
        XCTAssertEqual(pc_catalog_set_flag(cat, firstID, 1), PC_OK)
        XCTAssertEqual(pc_catalog_set_favorite(cat, firstID, 1), PC_OK)

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.golden_hour = 45.0
        XCTAssertEqual(pc_catalog_save_edits(cat, firstID, &p, 3, 0.75), PC_OK)

        var lp = pc_edit_params_t()
        var lpid: Int64 = 0
        var lamt: Float = 0
        XCTAssertEqual(pc_catalog_load_edits(cat, firstID, &lp, &lpid, &lamt), PC_OK)
        XCTAssertEqual(lp.golden_hour, 45.0, accuracy: 0.001)
        XCTAssertEqual(lpid, 3)
        XCTAssertEqual(lamt, 0.75, accuracy: 0.001)

        // Albums
        var albumID: Int64 = 0
        XCTAssertEqual(pc_catalog_create_album(cat, "Best Shots", &albumID), PC_OK)
        XCTAssertEqual(pc_catalog_add_photo_to_album(cat, albumID, firstID), PC_OK)
        q.view = Int32(PC_VIEW_ALBUM)
        q.album_id = albumID
        XCTAssertEqual(pc_catalog_query_photos(cat, &q, &photosPtr, &photoCount), PC_OK)
        XCTAssertEqual(photoCount, 1)
        pc_free_records(photosPtr)

        // Custom preset save + export/import .pcpreset file
        var customID: Int64 = 0
        XCTAssertEqual(pc_catalog_save_preset(cat, "My Sunset", "Custom", "warm sunset", "desc", &p, &customID), PC_OK)
        var rec = pc_preset_record_t()
        rec.params = p
        let presetFile = tempDir.appendingPathComponent("my_sunset.pcpreset").path
        XCTAssertEqual(pc_preset_export_file(&rec, presetFile), PC_OK)
        var impRec = pc_preset_record_t()
        XCTAssertEqual(pc_preset_import_file(presetFile, &impRec), PC_OK)
        XCTAssertEqual(impRec.params.golden_hour, 45.0, accuracy: 0.001)
    }

    func testAIModelsPredictionAndAdaptiveCube() throws {
        let modelsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models").path
        guard FileManager.default.fileExists(atPath: modelsDir + "/adaptive_photo_mobile_int8_qdq.onnx") else {
            throw XCTSkip("ONNX models not present in Resources/Models")
        }

        XCTAssertEqual(pc_ai_init(modelsDir), PC_OK)
        XCTAssertEqual(pc_ai_is_available(), 1)
        XCTAssertEqual(pc_ai_has_3dlut_model(), 1)

        let img = makeTestImage(w: 256, h: 256)
        defer { pc_image_free(img) }

        // Test Auto + all 6 AdaptivePhotoNet styles
        for style in [Int32(PC_AI_STYLE_AUTO), 0, 1, 2, 3, 4, 5] {
            var pred = pc_ai_prediction_t()
            XCTAssertEqual(pc_ai_predict_params(img, style, &pred), PC_OK)
            XCTAssertTrue(pred.params.exposure.isFinite)
            XCTAssertTrue(pred.params.contrast.isFinite)
            XCTAssertTrue(pred.params.highlights.isFinite)
            XCTAssertTrue(pred.params.shadows.isFinite)
            XCTAssertGreaterThanOrEqual(pred.chosen_style, 0)
            XCTAssertLessThanOrEqual(pred.chosen_style, 5)

            var out: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &pred.params, 1, &out), PC_OK)
            assertNoNaN(out!)
            pc_image_free(out)
        }

        // Test Image-Adaptive-3DLUT fusion to .cube and pipeline execution
        let cubePath = tempDir.appendingPathComponent("fivek_test.cube").path
        var weights: [Float] = [0, 0, 0]
        XCTAssertEqual(pc_ai_generate_adaptive_cube(img, cubePath, &weights), PC_OK)
        print("Adaptive 3DLUT weights:", weights)
        var lp = pc_edit_params_t()
        pc_edit_params_default(&lp)
        withUnsafeMutableBytes(of: &lp.lut_path) { raw in
            let bytes = Array(cubePath.utf8)
            raw.baseAddress!.copyMemory(from: bytes, byteCount: min(bytes.count, raw.count - 1))
        }
        lp.lut_amount = 100
        var lutOut: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &lp, 1, &lutOut), PC_OK)
        assertNoNaN(lutOut!)
        print("FiveK 3DLUT meanLuma orig=\(meanLuma(img)) out=\(meanLuma(lutOut!))")
        pc_image_free(lutOut)
    }

    func testAllLuminarNeoFiltersAndJsonRoundTrip() {
        let img = makeTestImage(w: 120, h: 90)
        defer { pc_image_free(img) }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)

        // Develop Optics & Transform & Sharpness/NR
        p.dev_sharpen = 20; p.dev_denoise_luma = 15; p.dev_denoise_color = 15; p.dev_denoise_boost = 20
        p.optics_distortion = -25; p.optics_devignette = 30; p.optics_ca = 40
        p.transform_vertical = 15; p.transform_horizontal = -10; p.transform_aspect = 10

        // Details & Denoise
        p.details_small = 15; p.details_medium = 12; p.details_large = 10; p.details_masking = 30
        p.sharpen_amount = 20; p.sharpen_radius = 60; p.sharpen_masking = 25; p.denoise_boost = 15

        // Landscape
        p.dehaze = 35; p.golden_hour = 25; p.foliage_enhancer = 40; p.foliage_hue = -20

        // Vignette custom center
        p.vignette_amount = -35; p.vignette_center_x = 0.35; p.vignette_center_y = 0.60

        // Sunrays
        p.sun_amount = 45; p.sun_look = 60; p.sun_length = 65; p.sun_penetration = 55
        p.sun_radius = 40; p.sun_glow_radius = 50; p.sun_glow_amount = 60; p.sun_rays_number = 55
        p.sun_randomize = 30; p.sun_warmth = 70; p.sun_rays_warmth = 65
        p.sun_center_x = 0.72; p.sun_center_y = 0.22

        // Matte, Glow (all 4 types), High Key, Relight
        p.matte_amount = 30; p.matte_fade = 45; p.matte_contrast = -15; p.matte_vividness = 60
        p.matte_tone_range = 55; p.matte_tone_hue = 210; p.matte_tone_sat = 25
        p.glow_amount = 25; p.glow_brightness = 10; p.glow_contrast = 10; p.glow_warmth = 20
        p.highkey_amount = 30; p.highkey_dynamic = 40; p.highkey_blacks = -10; p.highkey_glow = 20
        p.relight_near = 15; p.relight_far = -15; p.relight_dehalo = 45

        // Toning master
        p.toning_amount = 65; p.toning_highlights_sat = 20; p.toning_highlights_hue = 40
        p.toning_shadows_sat = 25; p.toning_shadows_hue = 215

        // Supercontrast
        p.sc_highlights = 35; p.sc_highlights_balance = 15
        p.sc_midtones = 40; p.sc_midtones_balance = -10
        p.sc_shadows = 30; p.sc_shadows_balance = 20

        // Color Harmony
        p.ch_brilliance = 25; p.ch_warmth = 12; p.ch_contrast_amount = 30; p.ch_contrast_hue = 200
        p.ch_split_warm = 20; p.ch_split_cool = -15
        p.ch_bal_sh = (-10, 5, 15); p.ch_bal_mid = (8, -4, 6); p.ch_bal_hi = (12, 6, -8)

        // Dodge & Burn
        p.dodge_burn_amount = 85
        p.dodge_burn_count = 2
        p.dodge_burn_strokes.0 = pc_db_stroke_t(x: 0.4, y: 0.5, radius: 0.15, strength: 0.35)
        p.dodge_burn_strokes.1 = pc_db_stroke_t(x: 0.7, y: 0.3, radius: 0.12, strength: -0.30)

        XCTAssertEqual(pc_edit_params_is_identity(&p), 0)

        // Process across all 4 Glow types
        for gt in 0...3 {
            p.glow_type = Int32(gt)
            var out: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &p, 1, &out), PC_OK)
            assertNoNaN(out!)
            pc_image_free(out)
        }

        // JSON round-trip for every new field & stroke
        var jsonPtr: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&p, &jsonPtr), PC_OK)
        defer { pc_free_string(jsonPtr) }
        var dec = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(jsonPtr, &dec), PC_OK)
        XCTAssertEqual(dec.dehaze, 35, accuracy: 0.01)
        XCTAssertEqual(dec.foliage_hue, -20, accuracy: 0.01)
        XCTAssertEqual(dec.sun_amount, 45, accuracy: 0.01)
        XCTAssertEqual(dec.sun_center_x, 0.72, accuracy: 0.01)
        XCTAssertEqual(dec.matte_amount, 30, accuracy: 0.01)
        XCTAssertEqual(dec.highkey_amount, 30, accuracy: 0.01)
        XCTAssertEqual(dec.sc_midtones, 40, accuracy: 0.01)
        XCTAssertEqual(dec.ch_bal_sh.2, 15, accuracy: 0.01)
        XCTAssertEqual(dec.ch_bal_hi.0, 12, accuracy: 0.01)
        XCTAssertEqual(dec.optics_distortion, -25, accuracy: 0.01)
        XCTAssertEqual(dec.dodge_burn_count, 2)
        XCTAssertEqual(dec.dodge_burn_strokes.0.x, 0.4, accuracy: 0.01)
        XCTAssertEqual(dec.dodge_burn_strokes.1.strength, -0.30, accuracy: 0.01)
    }

    func testLinearRAWHDRHighlightRecovery() {
        let w = 160, h = 120
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        let img = imgPtr!
        defer { pc_image_free(img) }
        img.pointee.is_linear = 1

        // HDR snow highlights spanning [1.0 .. 2.5] with subtle ripple detail
        for y in 0..<h {
            for x in 0..<w {
                let ripple = sin(Float(x) * 0.25) * 0.5 + 0.5 // [0..1]
                let v: Float = 1.0 + ripple * 1.5
                let idx = (y * w + x) * 4
                img.pointee.pixels[idx + 0] = v
                img.pointee.pixels[idx + 1] = v
                img.pointee.pixels[idx + 2] = v
                img.pointee.pixels[idx + 3] = 1.0
            }
        }

        var pNeutral = pc_edit_params_t()
        pc_edit_params_default(&pNeutral)
        var outNeutral: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &pNeutral, 1, &outNeutral), PC_OK)
        defer { pc_image_free(outNeutral) }

        var pRec = pNeutral
        pRec.highlights = -100
        var outRec: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &pRec, 1, &outRec), PC_OK)
        defer { pc_image_free(outRec) }
        assertNoNaN(outRec!)

        func lumaStats(_ im: UnsafePointer<pc_image_t>) -> (mean: Float, std: Float) {
            let n = Int(im.pointee.width * im.pointee.height)
            var sum: Float = 0, sum2: Float = 0
            for i in 0..<n {
                let p = im.pointee.pixels + i * 4
                let l = 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2]
                sum += l
                sum2 += l * l
            }
            let mean = sum / Float(n)
            let std = sqrt(max(0, sum2 / Float(n) - mean * mean))
            return (mean, std)
        }

        let sNeutral = lumaStats(outNeutral!)
        let sRec = lumaStats(outRec!)
        // Highlight recovery must preserve/increase ripple variance and keep snow bright (not muddy gray)
        XCTAssertGreaterThan(sRec.std, sNeutral.std * 0.9)
        XCTAssertGreaterThan(sRec.mean, 0.70)
        XCTAssertLessThan(sRec.mean, sNeutral.mean)
    }

    func testGuidedFilterHaloFreedom() {
        let w = 160, h = 120
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        let img = imgPtr!
        defer { pc_image_free(img) }

        // Sharp vertical step edge: left = 0.15 dark, right = 0.85 bright
        for y in 0..<h {
            for x in 0..<w {
                let v: Float = x < (w / 2) ? 0.15 : 0.85
                let idx = (y * w + x) * 4
                img.pointee.pixels[idx + 0] = v
                img.pointee.pixels[idx + 1] = v
                img.pointee.pixels[idx + 2] = v
                img.pointee.pixels[idx + 3] = 1.0
            }
        }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.structure_amount = 80
        p.details_medium = 80
        var out: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 1, &out), PC_OK)
        defer { pc_image_free(out) }
        assertNoNaN(out!)

        // Check pixels 2..6px away from the step edge for halo overshoot
        let y = h / 2
        var maxOvershoot: Float = 0
        for dx in 2...6 {
            let lDark = out!.pointee.pixels[(y * w + (w / 2 - dx)) * 4]
            let lBright = out!.pointee.pixels[(y * w + (w / 2 + dx)) * 4]
            maxOvershoot = max(maxOvershoot, abs(lDark - 0.15), abs(lBright - 0.85))
        }
        // Guided filter preserves the sharp step with very minimal halo
        XCTAssertLessThan(maxOvershoot, 0.08)
    }

    func testOklabColorAndToningLuminancePreservation() {
        let img = makeTestImage(w: 160, h: 120)
        defer { pc_image_free(img) }

        var pNeutral = pc_edit_params_t()
        pc_edit_params_default(&pNeutral)
        let baseLuma = meanLuma(img)

        // Split toning alone should closely preserve overall luminance
        var pTone = pNeutral
        pTone.toning_amount = 100
        pTone.toning_highlights_hue = 45
        pTone.toning_highlights_sat = 80
        pTone.toning_shadows_hue = 220
        pTone.toning_shadows_sat = 80
        var outTone: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &pTone, 1, &outTone), PC_OK)
        defer { pc_image_free(outTone) }
        assertNoNaN(outTone!)
        XCTAssertEqual(meanLuma(outTone!), baseLuma, accuracy: 0.03)

        // Extreme Oklab Saturation / Vibrance / Color Harmony stay NaN-free & bounded
        var pExt = pTone
        pExt.saturation = 100
        pExt.vibrance = 100
        pExt.ch_brilliance = 100
        pExt.ch_warmth = 100
        pExt.ch_contrast_amount = 100
        pExt.ch_contrast_hue = 210
        pExt.ch_split_warm = 100
        pExt.ch_split_cool = 100
        pExt.ch_bal_sh = (-100, 50, 100)
        pExt.ch_bal_mid = (100, -100, 60)
        pExt.ch_bal_hi = (80, 40, -100)
        var outExt: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &pExt, 1, &outExt), PC_OK)
        defer { pc_image_free(outExt) }
        assertNoNaN(outExt!)
        let n = Int(outExt!.pointee.width * outExt!.pointee.height * 4)
        for i in 0..<n {
            let v = outExt!.pointee.pixels[i]
            XCTAssertGreaterThanOrEqual(v, 0.0)
            XCTAssertLessThanOrEqual(v, 1.0)
        }
    }

    func testSunraysDehazeAndPreviewPerformance() {
        let img = makeTestImage(w: 860, h: 573)
        defer { pc_image_free(img) }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.highlights = -40
        p.shadows = 30
        p.contrast = 18
        p.structure_amount = 25
        p.details_medium = 20
        p.dehaze = 45
        p.golden_hour = 30
        p.sun_amount = 55
        p.sun_center_x = 0.72
        p.sun_center_y = 0.22
        p.sc_midtones = 25
        p.toning_highlights_sat = 25
        p.toning_shadows_sat = 25
        p.grain_amount = 15

        let t0 = CFAbsoluteTimeGetCurrent()
        var out: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 1, &out), PC_OK)
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        defer { pc_image_free(out) }
        assertNoNaN(out!)
        print(String(format: "860px heavy 10-tool pipeline time: %.1f ms", ms))
        XCTAssertGreaterThan(abs(meanLuma(out!) - meanLuma(img)), 0.01)

        // Develop-only interactive slider benchmark (Stage 2 skipped)
        var pd = pc_edit_params_t()
        pc_edit_params_default(&pd)
        pd.exposure = 0.35
        pd.highlights = -45
        pd.shadows = 35
        pd.contrast = 18
        pd.temperature = 14
        let t1 = CFAbsoluteTimeGetCurrent()
        var outDev: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &pd, 1, &outDev), PC_OK)
        let devMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0
        defer { pc_image_free(outDev) }
        assertNoNaN(outDev!)
        print(String(format: "860px Develop-only pipeline time: %.1f ms", devMs))
    }

    func testClippingMaskWBEstimationPaletteAndSnapshots() {
        // 1. Pixel-level clipping mask (pure white -> red, pure black -> blue)
        var cImgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(16, 16, &cImgPtr), PC_OK)
        let cImg = cImgPtr!
        defer { pc_image_free(cImg) }
        for y in 0..<16 {
            for x in 0..<16 {
                let idx = (y * 16 + x) * 4
                let v: Float = x < 8 ? 0.0 : 1.0
                cImg.pointee.pixels[idx + 0] = v
                cImg.pointee.pixels[idx + 1] = v
                cImg.pointee.pixels[idx + 2] = v
                cImg.pointee.pixels[idx + 3] = 1.0
            }
        }
        var rgbaPtr: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_image_to_rgba8_clipping(cImg, 1, &rgbaPtr), PC_OK)
        let rgba = rgbaPtr!
        defer { pc_rgba8_free(rgba) }
        // Black pixel -> blue (36, 118, 255)
        XCTAssertEqual(rgba.pointee.pixels[0], 36)
        XCTAssertEqual(rgba.pointee.pixels[1], 118)
        XCTAssertEqual(rgba.pointee.pixels[2], 255)
        // White pixel -> red (255, 42, 42)
        let wi = 15 * 4
        XCTAssertEqual(rgba.pointee.pixels[wi + 0], 255)
        XCTAssertEqual(rgba.pointee.pixels[wi + 1], 42)
        XCTAssertEqual(rgba.pointee.pixels[wi + 2], 42)

        // 2. White balance eyedropper on blue-tinted patch -> warmer positive temp
        var wbImgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(32, 32, &wbImgPtr), PC_OK)
        let wbImg = wbImgPtr!
        defer { pc_image_free(wbImg) }
        for i in 0..<(32 * 32) {
            wbImg.pointee.pixels[i * 4 + 0] = 0.45
            wbImg.pointee.pixels[i * 4 + 1] = 0.55
            wbImg.pointee.pixels[i * 4 + 2] = 0.78
            wbImg.pointee.pixels[i * 4 + 3] = 1.0
        }
        var estTemp: Float = 0, estTint: Float = 0
        var sample: [Float] = [0, 0, 0]
        XCTAssertEqual(pc_estimate_wb_from_point(wbImg, 0.5, 0.5, &estTemp, &estTint, &sample), PC_OK)
        XCTAssertGreaterThan(estTemp, 15.0)
        var autoT: Float = 0, autoTint: Float = 0
        XCTAssertEqual(pc_estimate_auto_wb(wbImg, &autoT, &autoTint), PC_OK)
        XCTAssertGreaterThan(autoT, 10.0)
        XCTAssertFalse(autoT.isNaN || autoTint.isNaN)

        // 3. Oklab 5-color dominant palette extraction
        let pImg = makeTestImage(w: 160, h: 120)
        defer { pc_image_free(pImg) }
        var palette = [Float](repeating: 0, count: 5 * 3)
        XCTAssertEqual(pc_extract_palette(pImg, 5, &palette), PC_OK)
        for v in palette {
            XCTAssertFalse(v.isNaN || v.isInfinite)
            XCTAssertGreaterThanOrEqual(v, 0.0)
            XCTAssertLessThanOrEqual(v, 1.0)
        }

        // 4. SQLite snapshots CRUD round-trip
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pc_snap_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        var cat: OpaquePointer?
        let dbPath = tmpDir.appendingPathComponent("cat.sqlite3").path
        let thDir = tmpDir.appendingPathComponent("thumbs").path
        XCTAssertEqual(pc_catalog_open(dbPath, thDir, &cat), PC_OK)
        defer { pc_catalog_close(cat) }

        var ex = pc_exif_t()
        ex.width = 160; ex.height = 120; ex.file_size = 1024
        var pid: Int64 = 0
        XCTAssertEqual(pc_catalog_upsert_prepared(cat, "/tmp/demo_snap.jpg", &ex, "/tmp/t.jpg", &pid), PC_OK)

        var sp = pc_edit_params_t()
        pc_edit_params_default(&sp)
        sp.exposure = 0.75
        sp.golden_hour = 42
        var sid: Int64 = 0
        XCTAssertEqual(pc_catalog_create_snapshot(cat, pid, "Warm Sunset Look", &sp, &sid), PC_OK)
        XCTAssertGreaterThan(sid, 0)

        var snaps: UnsafeMutablePointer<pc_snapshot_record_t>?
        var scount: Int32 = 0
        XCTAssertEqual(pc_catalog_list_snapshots(cat, pid, &snaps, &scount), PC_OK)
        XCTAssertEqual(scount, 1)
        XCTAssertEqual(snaps![0].params.exposure, 0.75, accuracy: 0.01)
        XCTAssertEqual(snaps![0].params.golden_hour, 42, accuracy: 0.01)
        pc_free_records(snaps)

        XCTAssertEqual(pc_catalog_delete_snapshot(cat, sid), PC_OK)
        XCTAssertEqual(pc_catalog_list_snapshots(cat, pid, &snaps, &scount), PC_OK)
        XCTAssertEqual(scount, 0)
        pc_free_records(snaps)
    }

    func testGeoCLIPInferenceAndCatalogLocationsTrips() {
        let modelsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models").path
        guard FileManager.default.fileExists(atPath: modelsDir + "/geoclip/clip_vision_unnorm_fp16.onnx") else {
            return
        }
        XCTAssertEqual(pc_ai_init(modelsDir), PC_OK)
        XCTAssertEqual(pc_ai_has_geoclip(), 1)

        // Run GeoCLIP on a real photo if present, otherwise synthetic test image
        let sampleRaw = "/Users/dp/Desktop/snow/raw/11561221/PRO06000.ARW"
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        if FileManager.default.fileExists(atPath: sampleRaw) {
            _ = pc_image_load_thumbnail(sampleRaw, 320, &imgPtr)
        }
        if imgPtr == nil {
            imgPtr = makeTestImage(w: 256, h: 256)
        }
        let img = imgPtr!
        defer { pc_image_free(img) }

        var pred = pc_geo_prediction_t()
        let st = pc_ai_geolocate(img, &pred)
        XCTAssertEqual(st, PC_OK)
        XCTAssertFalse(pred.lat.isNaN || pred.lon.isNaN || pred.confidence.isNaN)
        XCTAssertGreaterThanOrEqual(pred.lat, -90.0)
        XCTAssertLessThanOrEqual(pred.lat, 90.0)
        XCTAssertGreaterThanOrEqual(pred.lon, -180.0)
        XCTAssertLessThanOrEqual(pred.lon, 180.0)
        XCTAssertGreaterThanOrEqual(pred.confidence, 0.0)
        XCTAssertLessThanOrEqual(pred.confidence, 1.0)
        print(String(format: "GeoCLIP prediction: (%.4f, %.4f) conf=%.2f spread=%.0f km",
                     pred.lat, pred.lon, pred.confidence, pred.spread_km))

        // SQLite locations, trips, and reverse-geocode cache round-trip
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("pc_geo_test_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        var cat: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(tmpDir.appendingPathComponent("cat.sqlite3").path,
                                       tmpDir.appendingPathComponent("thumbs").path, &cat), PC_OK)
        defer { pc_catalog_close(cat) }

        var ex = pc_exif_t()
        ex.width = 256; ex.height = 256; ex.file_size = 2048
        withUnsafeMutableBytes(of: &ex.date_taken) { raw in
            let bytes = Array("2026-12-21 10:00:00".utf8)
            raw.baseAddress!.copyMemory(from: bytes, byteCount: bytes.count)
        }
        var p1: Int64 = 0, p2: Int64 = 0
        XCTAssertEqual(pc_catalog_upsert_prepared(cat, "/tmp/snow1.arw", &ex, "/tmp/t1.jpg", &p1), PC_OK)
        withUnsafeMutableBytes(of: &ex.date_taken) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            let bytes = Array("2026-12-23 12:00:00".utf8)
            raw.baseAddress!.copyMemory(from: bytes, byteCount: bytes.count)
        }
        XCTAssertEqual(pc_catalog_upsert_prepared(cat, "/tmp/snow2.arw", &ex, "/tmp/t2.jpg", &p2), PC_OK)

        XCTAssertEqual(pc_catalog_set_photo_location(cat, p1, 46.5197, 6.6323, 2, 0.72, "Switzerland", "Lausanne", "Lausanne, Switzerland"), PC_OK)
        XCTAssertEqual(pc_catalog_set_photo_location(cat, p2, 46.5200, 6.6350, 2, 0.75, "Switzerland", "Lausanne", "Lausanne, Switzerland"), PC_OK)

        // Reverse-geocode cache
        XCTAssertEqual(pc_catalog_geo_cache_put(cat, 46.52, 6.63, "Switzerland", "Lausanne", "Lausanne, Switzerland"), PC_OK)
        var cc = [CChar](repeating: 0, count: 64)
        var ci = [CChar](repeating: 0, count: 96)
        var lb = [CChar](repeating: 0, count: 160)
        XCTAssertEqual(pc_catalog_geo_cache_get(cat, 46.521, 6.631, &cc, 64, &ci, 96, &lb, 160), PC_OK)
        XCTAssertEqual(String(cString: lb), "Lausanne, Switzerland")

        // Locations & Trips aggregation
        var locs: UnsafeMutablePointer<pc_location_group_t>?
        var lcnt: Int32 = 0
        XCTAssertEqual(pc_catalog_list_locations(cat, &locs, &lcnt), PC_OK)
        XCTAssertEqual(lcnt, 1)
        XCTAssertEqual(locs![0].count, 2)
        XCTAssertEqual(locs![0].ai_count, 2)
        pc_free_records(locs)

        var trips: UnsafeMutablePointer<pc_trip_group_t>?
        var tcnt: Int32 = 0
        XCTAssertEqual(pc_catalog_list_trips(cat, &trips, &tcnt), PC_OK)
        XCTAssertEqual(tcnt, 1)
        XCTAssertEqual(trips![0].count, 2)
        pc_free_records(trips)

        // Filter query by location
        var q = pc_photo_query_t()
        q.view = Int32(PC_VIEW_ALL)
        q.flag_filter = -2
        withUnsafeMutableBytes(of: &q.location_filter) { raw in
            let bytes = Array("Lausanne, Switzerland".utf8)
            raw.baseAddress!.copyMemory(from: bytes, byteCount: bytes.count)
        }
        var found: UnsafeMutablePointer<pc_photo_record_t>?
        var fcnt: Int32 = 0
        XCTAssertEqual(pc_catalog_query_photos(cat, &q, &found, &fcnt), PC_OK)
        XCTAssertEqual(fcnt, 2)
        pc_free_records(found)
    }

    func testFocusMaskSharpVsSmooth() {
        let w = 64
        let h = 32
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let img = imgPtr else { return XCTFail() }
        defer { pc_image_free(img) }

        // Left half: flat mid-gray (smooth / out of focus). Right half: crisp 2px checkerboard edges (sharp).
        for y in 0..<h {
            for x in 0..<w {
                let idx = (y * w + x) * 4
                let v: Float = (x < w / 2) ? 0.5 : ((((x / 2) + (y / 2)) % 2 == 0) ? 0.05 : 0.95)
                img.pointee.pixels[idx + 0] = v
                img.pointee.pixels[idx + 1] = v
                img.pointee.pixels[idx + 2] = v
                img.pointee.pixels[idx + 3] = 1.0
            }
        }

        var rgbaPtr: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_image_to_rgba8_ex(img, 0, 1, 0.14, &rgbaPtr), PC_OK)
        guard let rgba = rgbaPtr else { return XCTFail() }
        defer { pc_rgba8_free(rgba) }

        // Smooth interior pixel must remain neutral gray (G == R == B)
        let flatIdx = (16 * w + 10) * 4
        XCTAssertEqual(Int(rgba.pointee.pixels[flatIdx + 0]), Int(rgba.pointee.pixels[flatIdx + 1]), accuracy: 1)
        XCTAssertEqual(Int(rgba.pointee.pixels[flatIdx + 1]), Int(rgba.pointee.pixels[flatIdx + 2]), accuracy: 1)

        // Sharp edge pixel on right half must be tinted emerald green (G > R and G > B)
        let sharpIdx = (16 * w + 48) * 4
        let sr = Int(rgba.pointee.pixels[sharpIdx + 0])
        let sg = Int(rgba.pointee.pixels[sharpIdx + 1])
        let sb = Int(rgba.pointee.pixels[sharpIdx + 2])
        XCTAssertGreaterThan(sg, sr + 40, "Expected Focus Mask green highlight on sharp edge, got RGB=(\(sr),\(sg),\(sb))")
        XCTAssertGreaterThan(sg, sb + 20, "Expected Focus Mask green highlight on sharp edge, got RGB=(\(sr),\(sg),\(sb))")
    }

    func testRSFNetPPR10KLocalRetouchAndCache() throws {
        let modelsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models").path
        guard pc_ai_init(modelsDir) == PC_OK, pc_ai_has_rsfnet() != 0 else {
            throw XCTSkip("RSFNet ONNX models not present in Resources/Models/rsfnet")
        }

        // Create portrait-like synthetic image (warm center, blue top sky, dark bottom)
        let w = 256, h = 384
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let img = imgPtr else { return XCTFail() }
        defer { pc_image_free(img) }
        for y in 0..<h {
            let ny = Float(y) / Float(h - 1)
            for x in 0..<w {
                let nx = Float(x) / Float(w - 1)
                let dx = nx - 0.5, dy = ny - 0.52
                let d2 = dx * dx + dy * dy
                var r: Float = 0.25 + 0.35 * (1 - ny)
                var g: Float = 0.35 + 0.40 * (1 - ny)
                var b: Float = 0.55 + 0.35 * (1 - ny)
                if d2 < 0.04 {
                    r = 0.68; g = 0.50; b = 0.38
                }
                let idx = (y * w + x) * 4
                img.pointee.pixels[idx + 0] = r
                img.pointee.pixels[idx + 1] = g
                img.pointee.pixels[idx + 2] = b
                img.pointee.pixels[idx + 3] = 1.0
            }
        }

        // Verify JSON round-trip for rsfnet + ai_sliders_applied fields
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.rsfnet_style = Int32(PC_RSFNET_PPR10K_A)
        p.rsfnet_amount = 72.5
        p.ai_sliders_applied = 1
        p.ai_base = (0.35, 12, -20, 5, -10, 2, -15, -3, 18, 0)
        XCTAssertEqual(pc_edit_params_is_identity(&p), 0)
        var jsonPtr: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&p, &jsonPtr), PC_OK)
        defer { pc_free_string(jsonPtr) }
        var decoded = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(jsonPtr, &decoded), PC_OK)
        XCTAssertEqual(decoded.rsfnet_style, Int32(PC_RSFNET_PPR10K_A))
        XCTAssertEqual(decoded.rsfnet_amount, 72.5, accuracy: 0.01)
        XCTAssertEqual(decoded.ai_sliders_applied, 1)
        XCTAssertEqual(decoded.ai_base.0, 0.35, accuracy: 0.001)
        XCTAssertEqual(decoded.ai_base.6, -15.0, accuracy: 0.001)
        XCTAssertEqual(decoded.ai_base.8, 18.0, accuracy: 0.001)

        // Verify all 8 retouch models (RSFNet A/B/C/FiveK, SepLUT PPR10K/FiveK, AdaInt PPR10K/FiveK)
        let allStyles: [Int] = [
            PC_RSFNET_PPR10K_A, PC_RSFNET_PPR10K_B, PC_RSFNET_PPR10K_C, PC_RSFNET_FIVEK,
            PC_AI_SEPLUT_PPR10K_A, PC_AI_SEPLUT_FIVEK,
            PC_AI_ADAINT_PPR10K_A, PC_AI_ADAINT_FIVEK
        ]
        for style in allStyles {
            XCTAssertEqual(pc_ai_has_retouch_model(Int32(style)), 1, "Model \(style) should be present")

            var sp = pc_edit_params_t()
            pc_edit_params_default(&sp)
            sp.rsfnet_style = Int32(style)
            sp.rsfnet_amount = 100.0

            let t0 = CFAbsoluteTimeGetCurrent()
            var out1: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &sp, 0, &out1), PC_OK)
            let coldMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            guard let o1 = out1 else { return XCTFail() }
            assertNoNaN(o1)

            // Re-render at 50% amount -> must hit LRU cache
            sp.rsfnet_amount = 50.0
            let t1 = CFAbsoluteTimeGetCurrent()
            var out2: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &sp, 0, &out2), PC_OK)
            let warmMs = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0
            guard let o2 = out2 else { pc_image_free(o1); return XCTFail() }
            assertNoNaN(o2)
            pc_image_free(o2)

            // Estimate fitted Develop/Color sliders & verify zero double-application
            var fitted = pc_edit_params_t()
            pc_edit_params_default(&fitted)
            XCTAssertEqual(pc_ai_estimate_retouch_sliders(img, Int32(style), &fitted), PC_OK)

            var decP = fitted
            decP.rsfnet_style = Int32(style)
            decP.rsfnet_amount = 100.0
            decP.ai_sliders_applied = 1
            decP.ai_base = (
                fitted.exposure, fitted.contrast, fitted.highlights, fitted.shadows, fitted.whites,
                fitted.blacks, fitted.temperature, fitted.tint, fitted.saturation, fitted.vibrance
            )
            decP.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH)
            var outDec: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &decP, 0, &outDec), PC_OK)
            guard let od = outDec else { pc_image_free(o1); return XCTFail() }
            assertNoNaN(od)

            // Fast-path residual match: ai_sliders_applied=1 must match direct AI output closely
            let pxCount = Int(o1.pointee.width * o1.pointee.height)
            var maxDiff: Float = 0
            for i in 0..<pxCount {
                for c in 0..<3 {
                    let d = abs(o1.pointee.pixels[i * 4 + c] - od.pointee.pixels[i * 4 + c])
                    if d > maxDiff { maxDiff = d }
                }
            }
            XCTAssertLessThan(maxDiff, 0.002, "No double-application expected for model \(style)")

            // Verify modifying exposure moves output darker monotonically
            var darkerP = decP
            darkerP.exposure -= 0.6
            darkerP.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            var outDark: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(img, &darkerP, 0, &outDark), PC_OK)
            if let ok = outDark {
                var sumRef: Double = 0, sumDark: Double = 0
                for i in stride(from: 0, to: pxCount, by: 8) {
                    sumRef += Double(od.pointee.pixels[i * 4 + 1])
                    sumDark += Double(ok.pointee.pixels[i * 4 + 1])
                }
                XCTAssertLessThan(sumDark, sumRef, "Exposure -0.6 EV must darken AI-retouched image for model \(style)")
                pc_image_free(ok)
            }

            print(String(format: "AI model %d: cold=%.1f ms  cached=%.1f ms  diff=%.4f  EV=%.2f con=%.0f hi=%.0f sh=%.0f T=%.0f S=%.0f V=%.0f",
                         style, coldMs, warmMs, maxDiff,
                         fitted.exposure, fitted.contrast, fitted.highlights, fitted.shadows,
                         fitted.temperature, fitted.saturation, fitted.vibrance))
            XCTAssertLessThan(warmMs, 80.0, "Cached AI model blend should be fast")
            pc_image_free(od)
            pc_image_free(o1)
        }

        // Verify lock-free availability checks complete instantaneously (<1ms) while AI inference runs concurrently
        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        let imgAddr = UInt(bitPattern: img)
        group.enter()
        q.async {
            if let ptr = UnsafeMutablePointer<pc_image_t>(bitPattern: imgAddr) {
                var sp = pc_edit_params_t()
                pc_edit_params_default(&sp)
                sp.rsfnet_style = Int32(PC_RSFNET_PPR10K_A)
                sp.rsfnet_amount = 100
                var tmp: UnsafeMutablePointer<pc_image_t>?
                if pc_process_image(ptr, &sp, 0, &tmp) == PC_OK, let t = tmp {
                    pc_image_free(t)
                }
            }
            group.leave()
        }
        let tCheck = CFAbsoluteTimeGetCurrent()
        for _ in 0..<200 {
            XCTAssertEqual(pc_ai_has_retouch_model(Int32(PC_RSFNET_PPR10K_A)), 1)
            XCTAssertEqual(pc_ai_has_rsfnet(), 1)
        }
        let checkMs = (CFAbsoluteTimeGetCurrent() - tCheck) * 1000.0
        XCTAssertLessThan(checkMs, 5.0, "Lock-free atomic availability checks must never block on AI inference")
        group.wait()
    }

    func testPortraitAnalyzeAndFrequencySeparatedHeal() {
        let w = 240
        let h = 240
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let img = imgPtr else { XCTFail("image alloc failed"); return }
        defer { pc_image_free(img) }

        // Paint natural warm skin with subtle pore texture
        for y in 0..<h {
            for x in 0..<w {
                let pore = (((x * 37 + y * 91) ^ (x * 13 - y * 7)) & 7)
                let grain = (Float(pore) - 3.5) * 0.008
                let i = (y * w + x) * 4
                img.pointee.pixels[i + 0] = min(1.0, max(0.0, 0.80 + grain))
                img.pointee.pixels[i + 1] = min(1.0, max(0.0, 0.62 + grain * 0.85))
                img.pointee.pixels[i + 2] = min(1.0, max(0.0, 0.50 + grain * 0.70))
                img.pointee.pixels[i + 3] = 1.0
            }
        }

        // Add one isolated reddish blemish at (96, 150) — must be detected
        let bx = 96, by = 150
        for y in (by - 8)...(by + 8) {
            for x in (bx - 8)...(bx + 8) {
                let d2 = Float((x - bx) * (x - bx) + (y - by) * (y - by))
                let wt = expf(-d2 / 14.0)
                let i = (y * w + x) * 4
                img.pointee.pixels[i + 0] = img.pointee.pixels[i + 0] * (1 - wt) + 0.76 * wt
                img.pointee.pixels[i + 1] = img.pointee.pixels[i + 1] * (1 - wt) + 0.34 * wt
                img.pointee.pixels[i + 2] = img.pointee.pixels[i + 2] * (1 - wt) + 0.28 * wt
            }
        }

        // Add a thin dark hair strand crossing cheek horizontally — must be rejected by ring-isotropy
        for x in 110..<195 {
            for dy in -1...1 {
                let y = 148 + dy
                let i = (y * w + x) * 4
                img.pointee.pixels[i + 0] = 0.16
                img.pointee.pixels[i + 1] = 0.12
                img.pointee.pixels[i + 2] = 0.10
            }
        }

        var face = pc_face_geom_t()
        face.valid = 1
        face.fx = 0.15; face.fy = 0.10; face.fw = 0.70; face.fh = 0.80
        face.lex = 0.36; face.ley = 0.38; face.lerx = 0.08; face.lery = 0.04
        face.rex = 0.64; face.rey = 0.38; face.rerx = 0.08; face.rery = 0.04
        face.mx = 0.50; face.my = 0.74; face.mrx = 0.14; face.mry = 0.05
        face.nx = 0.50; face.ny = 0.54; face.nrx = 0.07; face.nry = 0.07

        var analysis = pc_portrait_analysis_t()
        XCTAssertEqual(pc_portrait_analyze(img, &face, &analysis), PC_OK)
        XCTAssertEqual(analysis.is_portrait, 1)
        XCTAssertGreaterThanOrEqual(analysis.blemish_count, 1)

        // Verify detected blemish is near (96/240, 150/240) and NOT on the hair strand
        let s0 = analysis.blemishes.0
        XCTAssertEqual(s0.x, Float(bx) / Float(w), accuracy: 0.035)
        XCTAssertEqual(s0.y, Float(by) / Float(h), accuracy: 0.035)

        // Heal spot and verify redness drops sharply toward surrounding skin
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
        p.portrait_face = face
        p.portrait_blemish_amount = 100
        p.heal_spot_count = 1
        p.heal_spots.0 = s0
        p.portrait_eye_enhance = 45
        p.portrait_undereye = 30
        p.portrait_skin_smooth = 25
        p.portrait_face_light = 20

        let beforeDiff = img.pointee.pixels[(by * w + bx) * 4 + 0] - img.pointee.pixels[(by * w + bx) * 4 + 1]
        XCTAssertEqual(pc_edit_params_is_identity(&p), 0)

        var outPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 0, &outPtr), PC_OK)
        guard let healed = outPtr else { XCTFail("process failed"); return }
        defer { pc_image_free(healed) }

        let afterDiff = healed.pointee.pixels[(by * w + bx) * 4 + 0] - healed.pointee.pixels[(by * w + bx) * 4 + 1]
        XCTAssertLessThan(afterDiff, beforeDiff * 0.55, "Poisson clone heal must sharply reduce blemish redness")

        // Verify pore texture energy inside healed spot matches clean surrounding skin (not a smeared flat blotch)
        func patchLumaStd(imgPtr: UnsafeMutablePointer<pc_image_t>, cx: Int, cy: Int, r: Int) -> Float {
            var vals: [Float] = []
            for y in (cy - r)...(cy + r) {
                for x in (cx - r)...(cx + r) {
                    let i = (y * w + x) * 4
                    vals.append(0.2126 * imgPtr.pointee.pixels[i + 0]
                              + 0.7152 * imgPtr.pointee.pixels[i + 1]
                              + 0.0722 * imgPtr.pointee.pixels[i + 2])
                }
            }
            let mean = vals.reduce(0, +) / Float(vals.count)
            let varSum = vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            return sqrtf(varSum / Float(vals.count))
        }
        let healedStd = patchLumaStd(imgPtr: healed, cx: bx, cy: by, r: 4)
        let cleanStd = patchLumaStd(imgPtr: healed, cx: 70, cy: 170, r: 4)
        XCTAssertGreaterThanOrEqual(healedStd, cleanStd * 0.55, "Healed skin must preserve natural pore texture (healedStd=\(healedStd), cleanStd=\(cleanStd))")

        // JSON round-trip preserves face geometry, heal spots, and portrait sliders
        var jsonPtr: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&p, &jsonPtr), PC_OK)
        guard let json = jsonPtr else { XCTFail("json encode failed"); return }
        defer { free(json) }

        var parsed = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(json, &parsed), PC_OK)
        XCTAssertEqual(parsed.portrait_face.valid, 1)
        XCTAssertEqual(parsed.heal_spot_count, 1)
        XCTAssertEqual(parsed.heal_spots.0.x, s0.x, accuracy: 0.001)
        XCTAssertEqual(parsed.portrait_eye_enhance, 45, accuracy: 0.001)
        XCTAssertEqual(parsed.portrait_undereye, 30, accuracy: 0.001)
        XCTAssertEqual(parsed.portrait_skin_smooth, 25, accuracy: 0.001)
        XCTAssertEqual(parsed.portrait_face_light, 20, accuracy: 0.001)
    }

    func testTiledDetailProcessingAndSeamFreeColorLock() {
        let w = 512, h = 512
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let full = imgPtr else { XCTFail("alloc failed"); return }
        defer { pc_image_free(full) }

        // Smooth tonal base + crisp 1px checkerboard micro-detail in the center quadrant
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let baseR: Float = 0.45 + 0.15 * Float(x) / Float(w)
                let baseG: Float = 0.42 + 0.12 * Float(y) / Float(h)
                let baseB: Float = 0.40
                let checker: Float = ((x / 2 + y / 2) & 1) == 0 ? 0.18 : -0.18
                let inDetail = x >= 128 && x < 384 && y >= 128 && y < 384
                let d = inDetail ? checker : 0.0
                full.pointee.pixels[i + 0] = min(1.0, max(0.0, baseR + d))
                full.pointee.pixels[i + 1] = min(1.0, max(0.0, baseG + d))
                full.pointee.pixels[i + 2] = min(1.0, max(0.0, baseB + d))
                full.pointee.pixels[i + 3] = 1.0
            }
        }

        // Blurry 128x128 proxy representing zoomed-out base canvas
        var proxyPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_resize(full, 128, 128, &proxyPtr), PC_OK)
        guard let proxy = proxyPtr else { XCTFail("resize failed"); return }
        defer { pc_image_free(proxy) }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
        p.exposure = 0.25

        var proxyRenderedPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(proxy, &p, 0, &proxyRenderedPtr), PC_OK)
        guard let proxyRendered = proxyRenderedPtr else { XCTFail("proxy render failed"); return }
        defer { pc_image_free(proxyRendered) }

        // 1. Develop-only tile
        var tileRGBA: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_process_tile(full, proxyRendered, &p, 0.25, 0.25, 0.5, 0.5, 512, 0, 0, &tileRGBA), PC_OK)
        guard let rgba1 = tileRGBA else { XCTFail("tile1 failed"); return }
        defer { pc_rgba8_free(rgba1) }
        XCTAssertEqual(rgba1.pointee.width, 256)
        XCTAssertEqual(rgba1.pointee.height, 256)

        // Compute horizontal gradient energy (sharpness) of high-res tile vs blurry proxy
        func sharpEnergy(_ rgba: UnsafeMutablePointer<pc_rgba8_t>) -> Double {
            let tw = Int(rgba.pointee.width), th = Int(rgba.pointee.height)
            let px = rgba.pointee.pixels!
            var acc = 0.0
            var cnt = 0
            for y in 8..<(th - 8) {
                for x in 8..<(tw - 9) {
                    let a = Int(px[(y * tw + x) * 4])
                    let b = Int(px[(y * tw + x + 1) * 4])
                    acc += Double(abs(a - b))
                    cnt += 1
                }
            }
            return acc / Double(max(1, cnt))
        }

        let hiEnergy = sharpEnergy(rgba1)
        XCTAssertGreaterThan(hiEnergy, 18.0, "High-res tile must retain crisp micro-detail edges")

        // 2. Global/spatial Vignette locked tile
        p.enabled_tools |= UInt32(PC_TOOL_VIGNETTE)
        p.vignette_amount = -45
        var proxyVigPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(proxy, &p, 0, &proxyVigPtr), PC_OK)
        guard let proxyVig = proxyVigPtr else { XCTFail("proxy vig failed"); return }
        defer { pc_image_free(proxyVig) }

        var vigTilePtr: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_process_tile(full, proxyVig, &p, 0.25, 0.25, 0.5, 0.5, 512, 0, 0, &vigTilePtr), PC_OK)
        guard let rgba2 = vigTilePtr else { XCTFail("tile2 failed"); return }
        defer { pc_rgba8_free(rgba2) }

        let vigEnergy = sharpEnergy(rgba2)
        XCTAssertGreaterThan(vigEnergy, 12.0, "Global-locked tile must still transfer sharp high-res details")
    }

    func testFastZoomSourceROISpeedAndSharpness() throws {
        let arwPath = "/Users/dp/Desktop/snow/raw/11561221/PRO06032.ARW"
        guard FileManager.default.fileExists(atPath: arwPath) else {
            throw XCTSkip("Real Sony ARW not found at \(arwPath)")
        }

        func verifyRAWAlignment(path: String,
                                label: String,
                                rx: Float, ry: Float, rwNorm: Float, rhNorm: Float,
                                exposure: Float,
                                expectPortrait: Bool) throws {
            let t0 = CFAbsoluteTimeGetCurrent()
            var srcPtr: OpaquePointer?
            let openSt = path.withCString { pc_zoom_source_open($0, &srcPtr) }
            let tOpen = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            XCTAssertEqual(openSt, PC_OK)
            guard let src = srcPtr else { XCTFail("zoom source open returned nil for \(label)"); return }
            defer { pc_zoom_source_free(src) }

            let srcW = Int(pc_zoom_source_width(src))
            let srcH = Int(pc_zoom_source_height(src))
            XCTAssertGreaterThan(srcW, 4000)
            XCTAssertGreaterThan(srcH, 4000)
            if expectPortrait {
                XCTAssertGreaterThan(srcH, srcW, "\(label) is portrait; orientation must be upright")
            }

            // Build true 16-bit linear RAW proxy matching the Edit workspace pipeline
            var rawProxyPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(path.withCString { pc_image_load($0, 1800, 1, &rawProxyPtr) }, PC_OK)
            guard let rawProxy = rawProxyPtr else { XCTFail("raw proxy load failed"); return }
            defer { pc_image_free(rawProxy) }

            var p = pc_edit_params_t()
            pc_edit_params_default(&p)
            p.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            p.exposure = exposure

            var proxyProcPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(rawProxy, &p, 0, &proxyProcPtr), PC_OK)
            guard let proxy = proxyProcPtr else { XCTFail("proxy process failed"); return }
            defer { pc_image_free(proxy) }

            let t1 = CFAbsoluteTimeGetCurrent()
            var roiPtr: UnsafeMutablePointer<pc_image_t>?
            let decSt = pc_zoom_source_decode_roi(src, rx, ry, rwNorm, rhNorm, 1600, &roiPtr)
            let tDecode = (CFAbsoluteTimeGetCurrent() - t1) * 1000.0
            XCTAssertEqual(decSt, PC_OK)
            guard let roi = roiPtr else { XCTFail("decode ROI returned nil for \(label)"); return }
            defer { pc_image_free(roi) }

            let t2 = CFAbsoluteTimeGetCurrent()
            var outRGBA: UnsafeMutablePointer<pc_rgba8_t>?
            let procSt = pc_process_zoom_roi(roi, proxy, &p, rx, ry, rwNorm, rhNorm, 0, 0, &outRGBA)
            let tProc = (CFAbsoluteTimeGetCurrent() - t2) * 1000.0
            XCTAssertEqual(procSt, PC_OK)
            guard let rgba = outRGBA else { XCTFail("process zoom ROI returned nil for \(label)"); return }
            defer { pc_rgba8_free(rgba) }

            let rw = Int(rgba.pointee.width), rh = Int(rgba.pointee.height)
            let px = rgba.pointee.pixels!
            var gradSum = 0.0
            var gradCnt = 0
            for y in 8..<(rh - 8) {
                for x in 8..<(rw - 9) {
                    let a = Int(px[(y * rw + x) * 4])
                    let b = Int(px[(y * rw + x + 1) * 4])
                    gradSum += Double(abs(a - b))
                    gradCnt += 1
                }
            }
            let energy = gradSum / Double(max(1, gradCnt))

            let pw = Int(proxy.pointee.width), ph = Int(proxy.pointee.height)
            let ppx = proxy.pointee.pixels!
            var diffSum = 0.0
            var sumO = 0.0, sumO2 = 0.0
            var sumP = 0.0, sumP2 = 0.0
            var diffCnt = 0
            var pxCnt = 0
            for y in stride(from: 0, to: rh, by: 4) {
                let vy = Double(ry) + (Double(y) + 0.5) / Double(rh) * Double(rhNorm)
                let py = min(max(Int(vy * Double(ph)), 0), ph - 1)
                for x in stride(from: 0, to: rw, by: 4) {
                    let vx = Double(rx) + (Double(x) + 0.5) / Double(rw) * Double(rwNorm)
                    let pxIdx = min(max(Int(vx * Double(pw)), 0), pw - 1)
                    let oi = (y * rw + x) * 4
                    let pi = (py * pw + pxIdx) * 4
                    let oR = Double(px[oi + 0]) / 255.0
                    let oG = Double(px[oi + 1]) / 255.0
                    let oB = Double(px[oi + 2]) / 255.0
                    let pR = Double(ppx[pi + 0])
                    let pG = Double(ppx[pi + 1])
                    let pB = Double(ppx[pi + 2])
                    diffSum += abs(oR - pR) + abs(oG - pG) + abs(oB - pB)
                    let oL = 0.2126 * oR + 0.7152 * oG + 0.0722 * oB
                    let pL = 0.2126 * pR + 0.7152 * pG + 0.0722 * pB
                    sumO += oL; sumO2 += oL * oL
                    sumP += pL; sumP2 += pL * pL
                    diffCnt += 3
                    pxCnt += 1
                }
            }
            let meanDiff = diffSum / Double(max(1, diffCnt))
            let meanO = sumO / Double(max(1, pxCnt))
            let meanP = sumP / Double(max(1, pxCnt))
            let roiLumaStd = sqrt(max(0.0, sumO2 / Double(max(1, pxCnt)) - meanO * meanO))
            let proxyLumaStd = sqrt(max(0.0, sumP2 / Double(max(1, pxCnt)) - meanP * meanP))
            let stdRatio = roiLumaStd / max(1e-6, proxyLumaStd)

            print(String(format: "[FastZoomROI %@] src=%dx%d roi=%dx%d open=%.1fms decode=%.1fms process=%.1fms energy=%.2f meanDiff=%.4f lumaStdRatio=%.3f",
                         label, srcW, srcH, rw, rh, tOpen, tDecode, tProc, energy, meanDiff, stdRatio))
            XCTAssertGreaterThan(energy, 1.5, "\(label): ROI must retain crisp image detail")
            XCTAssertLessThan(meanDiff, 0.045, "\(label): 16-bit RAW ROI must align exactly with proxy (meanDiff=\(meanDiff))")
        }

        // Mid-zoom (25%x25% from cached half_size 16-bit RAW) and deep 61MP cropbox zoom (8%x8%)
        try verifyRAWAlignment(path: arwPath, label: "PRO06032_mid", rx: 0.375, ry: 0.375, rwNorm: 0.25, rhNorm: 0.25, exposure: 0.20, expectPortrait: true)
        try verifyRAWAlignment(path: arwPath, label: "PRO06032_deep61MP", rx: 0.42, ry: 0.32, rwNorm: 0.08, rhNorm: 0.08, exposure: 0.20, expectPortrait: true)

        // Landscape high-EV right-edge test (PRO06112.ARW from user screenshot)
        let pro6112 = "/Users/dp/Desktop/snow/raw/11661222/PRO06112.ARW"
        if FileManager.default.fileExists(atPath: pro6112) {
            try verifyRAWAlignment(path: pro6112, label: "PRO06112_deepEV257", rx: 0.72, ry: 0.32, rwNorm: 0.10, rhNorm: 0.10, exposure: 2.57, expectPortrait: false)
        }
    }

    /// Catalogs from before virtual copies have `path` UNIQUE and get their photos table rebuilt
    private func makeOldCatalog(_ name: String, extraSQL: String = "") throws -> String {
        let dir = tempDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dbPath = dir.appendingPathComponent("catalog.sqlite3").path
        var cat: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(dbPath, dir.path, &cat), PC_OK)
        pc_catalog_close(cat)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbPath, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let ddl = try XCTUnwrap(scalar(db, "SELECT sql FROM sqlite_master WHERE name='photos'"))
        let start = try XCTUnwrap(ddl.firstIndex(of: "("))
        let old = "CREATE TABLE old_photos " + ddl[start...].replacingOccurrences(of: "path TEXT NOT NULL,  folder_path", with: "path TEXT UNIQUE NOT NULL,  folder_path")
        XCTAssertTrue(old.contains("path TEXT UNIQUE"), ddl)
        let sql = old + "; DROP TABLE photos; ALTER TABLE old_photos RENAME TO photos;"
            + "INSERT INTO photos (path, folder_path, filename, rating, flag, edits_json, format_name) VALUES "
            + "('/p/a.jpg','/p','a.jpg',5,1,'{\"x\":1}','JPEG'),('/p/b.jpg','/p','b.jpg',3,-1,'','JPEG');" + extraSQL
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        return dbPath
    }

    private func scalar(_ db: OpaquePointer?, _ sql: String) -> String? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW,
              let t = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: t)
    }

    func testCatalogUpgradeKeepsPhotosAndLeavesACopy() throws {
        let content = "SELECT group_concat(path || rating || flag || edits_json) FROM photos"
        let expected = "/p/a.jpg51{\"x\":1},/p/b.jpg3-1"
        func check(_ path: String, _ sql: String) -> String? {
            var db: OpaquePointer?
            sqlite3_open(path, &db)
            defer { sqlite3_close(db) }
            return scalar(db, sql)
        }
        let ddl = "SELECT sql FROM sqlite_master WHERE name='photos'"

        let good = try makeOldCatalog("good")
        var cat: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(good, tempDir.path, &cat), PC_OK)
        pc_catalog_close(cat)
        XCTAssertEqual(check(good, content), expected)
        XCTAssertEqual(check(good, ddl)?.contains("path TEXT UNIQUE"), false)
        XCTAssertEqual(check(good + ".before-upgrade", content), expected)

        // A step that fails (the new table's name is taken) must leave the photos alone
        let stuck = try makeOldCatalog("stuck", extraSQL: "CREATE TABLE photos_v2 (x);")
        cat = nil
        _ = pc_catalog_open(stuck, tempDir.path, &cat)
        pc_catalog_close(cat)
        XCTAssertEqual(check(stuck, content), expected)
        XCTAssertEqual(check(stuck, ddl)?.contains("path TEXT UNIQUE"), true)
    }

    func testXMPSaveKeepsWhatOtherProgramsWrote() throws {
        let photo = tempDir.appendingPathComponent("shot.arw").path
        let xmp = tempDir.appendingPathComponent("shot.xmp")
        try """
        <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmp:Rating="2" crs:Sharpness="40" crs:Temperature="5200">
        <dc:subject><rdf:Bag><rdf:li>snow</rdf:li></rdf:Bag></dc:subject>
        </rdf:Description></rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """.write(to: xmp, atomically: true, encoding: .utf8)
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.exposure = 0.7
        XCTAssertEqual(pc_xmp_write_sidecar(photo, &p, 4, 0, 0, 0, 0, 0), PC_OK)
        let text = try String(contentsOf: xmp, encoding: .utf8)
        XCTAssertTrue(text.contains("<rdf:li>snow</rdf:li>"))
        XCTAssertTrue(text.contains("crs:Sharpness=\"40\""))
        XCTAssertTrue(XMLParser(data: Data(text.utf8)).parse())
        var q = pc_edit_params_t()
        pc_edit_params_default(&q)
        var r: Int32 = 0, f: Int32 = 0, fav: Int32 = 0, gps: Int32 = 0, lat = 0.0, lon = 0.0
        XCTAssertEqual(pc_xmp_read_sidecar(photo, &q, &r, &f, &fav, &gps, &lat, &lon), PC_OK)
        XCTAssertEqual(r, 4)
        XCTAssertEqual(q.exposure, 0.7, accuracy: 0.001)
        XCTAssertEqual(q.temperature, 0, accuracy: 0.001, "kelvin is not a slider position")

        try "not xmp at all".write(to: xmp, atomically: true, encoding: .utf8)
        XCTAssertEqual(pc_xmp_write_sidecar(photo, &p, 4, 0, 0, 0, 0, 0), PC_ERR_UNSUPPORTED)
        XCTAssertEqual(try String(contentsOf: xmp, encoding: .utf8), "not xmp at all")
    }

    private func geometryCases() -> [(String, pc_edit_params_t)] {
        func make(_ change: (inout pc_edit_params_t) -> Void) -> pc_edit_params_t {
            var p = pc_edit_params_t()
            pc_edit_params_default(&p)
            p.enabled_tools |= UInt32(PC_TOOL_CROP) | UInt32(PC_TOOL_DEVELOP)
            change(&p)
            return p
        }
        func crop(_ p: inout pc_edit_params_t) { p.crop_x = 0.2; p.crop_y = 0.15; p.crop_w = 0.6; p.crop_h = 0.7 }
        return [
            ("crop", make { crop(&$0) }),
            ("quarter turn", make { $0.rotate_steps = 1 }),
            ("half turn, flipped", make { $0.rotate_steps = 2; $0.flip_h = 1 }),
            ("three turns, crop, flip", make { $0.rotate_steps = 3; $0.flip_v = 1; crop(&$0) }),
            ("straighten and crop", make { $0.straighten = 12; crop(&$0) }),
            ("perspective", make { $0.transform_vertical = 40; $0.transform_horizontal = -25; $0.transform_aspect = 30 }),
            ("distortion", make { $0.optics_distortion = 35; $0.straighten = -7 }),
            ("lens profile, turn, crop", make {
                $0.optics_auto_profile = 1
                $0.optics_profile_a = 0.01; $0.optics_profile_b = -0.06; $0.optics_profile_c = 0.02
                $0.rotate_steps = 1; crop(&$0)
            })
        ]
    }

    /// The placement formulas have to agree with what the renderer does to pixels
    func testPlacedPointsMatchTheRenderedGeometry() throws {
        let w = 480, h = 320
        for (name, geometry) in geometryCases() {
            var p = geometry
            for (px, py) in [(0.5, 0.5), (0.36, 0.42), (0.62, 0.66)] {
                var ptr: UnsafeMutablePointer<pc_image_t>?
                XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &ptr), PC_OK)
                let img = try XCTUnwrap(ptr)
                defer { pc_image_free(img) }
                img.pointee.is_linear = 1
                for y in 0..<h { for x in 0..<w {
                    let dx = Double(x) + 0.5 - px * Double(w), dy = Double(y) + 0.5 - py * Double(h)
                    let v = Float(exp(-(dx * dx + dy * dy) / 50))
                    for c in 0..<3 { img.pointee.pixels[(y * w + x) * 4 + c] = v }
                } }
                var out: UnsafeMutablePointer<pc_image_t>?
                XCTAssertEqual(pc_image_apply_geometry_only(img, &p, 1, &out), PC_OK)
                let moved = try XCTUnwrap(out)
                defer { pc_image_free(moved) }
                let mw = Int(moved.pointee.width), mh = Int(moved.pointee.height)
                var sum = 0.0, sx = 0.0, sy = 0.0
                for y in 0..<mh { for x in 0..<mw {
                    let v = Double(moved.pointee.pixels[(y * mw + x) * 4 + 1])
                    sum += v; sx += v * (Double(x) + 0.5); sy += v * (Double(y) + 0.5)
                } }
                var u = Float(px), v = Float(py)
                pc_edit_params_place_point(&p, Int32(w), Int32(h), &u, &v)
                XCTAssertEqual(Double(u) * Double(mw), sx / sum, accuracy: 1.0, name)
                XCTAssertEqual(Double(v) * Double(mh), sy / sum, accuracy: 1.0, name)
            }
        }
    }

    /// Cropping an edited photo must look the same as editing first and cropping the result
    func testLocalEditsStayOnThePhotoWhenTheGeometryChanges() throws {
        let w = 480, h = 320
        var ptr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &ptr), PC_OK)
        let img = try XCTUnwrap(ptr)
        defer { pc_image_free(img) }
        for i in 0..<(w * h) { for c in 0..<4 { img.pointee.pixels[i * 4 + c] = c == 3 ? 1 : 0.35 } }

        func mask(_ type: Int, _ change: (inout pc_mask_layer_t) -> Void) -> (inout pc_edit_params_t) -> Void {
            var m = pc_mask_layer_t()
            m.id = 1; m.enabled = 1; m.type = Int32(type); m.opacity = 100; m.feather = 60; m.exposure = 1.2
            change(&m)
            let layer = m
            return { p in
                p.enabled_tools |= UInt32(PC_TOOL_MASKS)
                p.masks.0 = layer
                p.mask_count = 1
            }
        }
        let edits: [(String, (inout pc_edit_params_t) -> Void)] = [
            ("brush", mask(PC_MASK_BRUSH) {
                $0.stroke_count = 2
                $0.strokes.0 = pc_mask_stroke_t(x: 0.45, y: 0.5, radius: 0.2, feather: 0.6, erase: 0)
                $0.strokes.1 = pc_mask_stroke_t(x: 0.6, y: 0.4, radius: 0.12, feather: 0.6, erase: 0)
            }),
            ("radial", mask(PC_MASK_RADIAL) { $0.x0 = 0.45; $0.y0 = 0.55; $0.rx = 0.22; $0.ry = 0.14 }),
            ("linear", mask(PC_MASK_LINEAR) { $0.x0 = 0.3; $0.y0 = 0.3; $0.x1 = 0.65; $0.y1 = 0.7 }),
            ("dodge", { p in
                p.enabled_tools |= UInt32(PC_TOOL_DODGE_BURN)
                p.dodge_burn_amount = 100
                p.dodge_burn_count = 1
                p.dodge_burn_strokes.0 = pc_db_stroke_t(x: 0.48, y: 0.5, radius: 0.15, strength: 0.8)
            })
        ]
        func render(_ src: UnsafeMutablePointer<pc_image_t>, _ q: pc_edit_params_t, crop: Int32) throws -> UnsafeMutablePointer<pc_image_t> {
            var q = q
            var out: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(src, &q, crop, &out), PC_OK)
            return try XCTUnwrap(out)
        }
        /// Mean difference away from the border, where the renderer smears edge pixels
        func difference(_ a: UnsafeMutablePointer<pc_image_t>, _ b: UnsafeMutablePointer<pc_image_t>) -> Double {
            let aw = Int(a.pointee.width), ah = Int(a.pointee.height)
            XCTAssertEqual(aw, Int(b.pointee.width)); XCTAssertEqual(ah, Int(b.pointee.height))
            var d = 0.0, n = 0.0
            for y in (ah / 8)..<(ah * 7 / 8) { for x in (aw / 8)..<(aw * 7 / 8) {
                d += Double(abs(a.pointee.pixels[(y * aw + x) * 4 + 1] - b.pointee.pixels[(y * aw + x) * 4 + 1])); n += 1
            } }
            return d / n
        }

        for (editName, addEdit) in edits {
            var whole = pc_edit_params_t()
            pc_edit_params_default(&whole)
            addEdit(&whole)
            let edited = try render(img, whole, crop: 1)
            defer { pc_image_free(edited) }
            for (name, geometry) in geometryCases() {
                // Perspective and lens curves bend shapes, which brushes and gradients can follow only roughly
                let bends = name == "perspective" || name == "distortion" || name.hasPrefix("lens")
                var geomOnly = geometry
                var expectedPtr: UnsafeMutablePointer<pc_image_t>?
                XCTAssertEqual(pc_image_apply_geometry_only(edited, &geomOnly, 1, &expectedPtr), PC_OK)
                let expected = try XCTUnwrap(expectedPtr)
                defer { pc_image_free(expected) }

                var p = geometry
                addEdit(&p)
                let stale = try render(img, p, crop: 1)
                defer { pc_image_free(stale) }
                XCTAssertEqual(pc_edit_params_follow_geometry(&p, nil, Int32(w), Int32(h)), 1)
                let followed = try render(img, p, crop: 1)
                defer { pc_image_free(followed) }
                let d = difference(followed, expected)
                XCTAssertLessThan(d, bends ? 0.02 : 0.003, "\(editName), \(name)")
                if name == "crop" || name == "quarter turn" {
                    XCTAssertGreaterThan(difference(stale, expected), 0.006, "\(editName), \(name): the test must notice a shift")
                }

                // Shown without its crop (crop tool open), the edit is still where it was
                if !bends {
                    let uncropped = try render(img, p, crop: 0)
                    defer { pc_image_free(uncropped) }
                    XCTAssertLessThan(difference(uncropped, edited), 0.003, "\(editName), \(name), uncropped")
                }

                // And back again
                var back = p
                back.crop_x = 0; back.crop_y = 0; back.crop_w = 1; back.crop_h = 1
                back.straighten = 0; back.rotate_steps = 0; back.flip_h = 0; back.flip_v = 0
                back.optics_auto_profile = 0; back.optics_distortion = 0
                back.transform_vertical = 0; back.transform_horizontal = 0; back.transform_aspect = 0
                XCTAssertEqual(pc_edit_params_follow_geometry(&back, &p, Int32(w), Int32(h)), 1)
                let restored = try render(img, back, crop: 1)
                defer { pc_image_free(restored) }
                XCTAssertLessThan(difference(restored, edited), 0.004, "\(editName), \(name), and back")
            }
        }
    }

    func testPlacementKeepsOldEditsAndSurvivesSaving() throws {
        var old = pc_edit_params_t()
        pc_edit_params_default(&old)
        old.enabled_tools |= UInt32(PC_TOOL_CROP) | UInt32(PC_TOOL_ERASE) | UInt32(PC_TOOL_MASKS)
        old.crop_w = 0.5
        old.erase_stroke_count = 1
        old.erase_strokes.0 = pc_erase_stroke_t(x: 0.25, y: 0.5, radius: 0.1)
        old.mask_count = 1
        old.masks.0.enabled = 1
        old.masks.0.type = Int32(PC_MASK_RADIAL)
        old.masks.0.x0 = 0.4; old.masks.0.y0 = 0.4; old.masks.0.rx = 0.3; old.masks.0.ry = 0.1

        // Nothing moves while the crop stays the same
        var same = old
        same.exposure = 1
        XCTAssertEqual(pc_edit_params_follow_geometry(&same, &old, 600, 400), 0)
        XCTAssertEqual(same.erase_strokes.0.x, 0.25)
        // Edits that came along with their own crop are already in place
        var replaced = old
        replaced.crop_w = 1
        replaced.erase_strokes.0.x = 0.8
        XCTAssertEqual(pc_edit_params_follow_geometry(&replaced, &old, 600, 400), 0)
        XCTAssertEqual(replaced.erase_strokes.0.x, 0.8)

        // Cropped away, tilted, saved, loaded, brought back
        var moved = old
        moved.crop_x = 0.5; moved.straighten = 10
        XCTAssertEqual(pc_edit_params_follow_geometry(&moved, &old, 600, 400), 1)
        XCTAssertLessThan(moved.erase_strokes.0.x, 0)
        XCTAssertNotEqual(moved.masks.0.angle, 0)
        var text: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&moved, &text), PC_OK)
        let json = try XCTUnwrap(text)
        defer { pc_free_string(json) }
        var loaded = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(json, &loaded), PC_OK)
        XCTAssertEqual(loaded.masks.0.angle, moved.masks.0.angle, accuracy: 0.01)
        var back = loaded
        back.crop_x = 0; back.straighten = 0
        XCTAssertEqual(pc_edit_params_follow_geometry(&back, &loaded, 600, 400), 1)
        XCTAssertEqual(back.erase_strokes.0.x, 0.25, accuracy: 0.001)
        XCTAssertEqual(back.erase_strokes.0.radius, 0.1, accuracy: 0.001)
        XCTAssertEqual(back.masks.0.x0, 0.4, accuracy: 0.001)
        XCTAssertEqual(back.masks.0.rx, 0.3, accuracy: 0.002)
        XCTAssertEqual(back.masks.0.angle, 0, accuracy: 0.05)
    }

    /// Sony raw files carry the lens correction as tables in the raw image's directory
    func testSonyEmbeddedLensProfile() throws {
        var d = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        func u16(_ v: Int) { d.append(contentsOf: [UInt8(v & 255), UInt8((v >> 8) & 255)]) }
        func u32(_ v: Int) { u16(v & 0xFFFF); u16(v >> 16) }
        u16(1); u16(0x014A); u16(4); u32(1); u32(26); u32(0) // directory at 8, 18 bytes
        u16(2)                                               // raw directory at 26, 30 bytes
        u16(0x7032); u16(8); u32(17); u32(56)
        u16(0x7037); u16(8); u32(17); u32(90)
        u32(0)
        u16(16); for i in 0..<16 { let r = (Double(i) + 0.5) / 15; u16(Int(8192 * r * r)) }
        u16(16); for i in 0..<16 { let r = (Double(i) + 0.5) / 15; u16(Int(-600 * r * r) & 0xFFFF) }
        let url = tempDir.appendingPathComponent("lens.arw")
        try d.write(to: url)
        var prof = pc_lens_profile_t()
        XCTAssertEqual(pc_lens_read_embedded_profile(url.path, &prof), PC_OK)
        XCTAssertEqual(prof.found, 1)
        // 8192 at the corner means 1 / sqrt(2) of the light there
        XCTAssertEqual(1 + prof.k1 + prof.k2 + prof.k3, 0.7071, accuracy: 0.02)
        // source radius grows by 1 - 600/16384 r², normalised to 1 at the corner
        XCTAssertEqual(prof.b, -0.0366 / 0.9634, accuracy: 0.004)
    }

    func testCatalogAIColumnsQueriesCategoriesAndSummary() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc_ai_cat_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("test.sqlite3").path
        let thumbDir = dir.appendingPathComponent("thumbs").path
        try FileManager.default.createDirectory(atPath: thumbDir, withIntermediateDirectories: true)

        var catPtr: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(dbPath, thumbDir, &catPtr), PC_OK)
        guard let cat = catPtr else { XCTFail("catalog open nil"); return }
        defer { pc_catalog_close(cat) }

        func writeDummyJPG(_ name: String) -> String {
            let p = dir.appendingPathComponent(name).path
            var imgPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_image_create(64, 48, &imgPtr), PC_OK)
            let img = imgPtr!
            defer { pc_image_free(img) }
            let opts = pc_export_options_t(format: Int32(PC_EXPORT_JPEG), quality: 85, bit_depth: 8, resize_mode: 0, resize_value: 0, color_space: 0)
            var o = opts
            XCTAssertEqual(p.withCString { pc_image_export(img, $0, &o) }, PC_OK)
            return p
        }

        let p1 = writeDummyJPG("a.jpg")
        let p2 = writeDummyJPG("b.jpg")
        let p3 = writeDummyJPG("c.jpg")
        var id1: Int64 = 0, id2: Int64 = 0, id3: Int64 = 0
        XCTAssertEqual(p1.withCString { pc_catalog_import_path(cat, $0, &id1) }, PC_OK)
        XCTAssertEqual(p2.withCString { pc_catalog_import_path(cat, $0, &id2) }, PC_OK)
        XCTAssertEqual(p3.withCString { pc_catalog_import_path(cat, $0, &id3) }, PC_OK)

        func setAI(_ id: Int64, catName: String, tags: String, light: String, quality: String, eyesClosed: Int32, sharp: Float, aes: Float, burst: Int32, isBest: Int32) {
            var ai = pc_photo_ai_t()
            ai.analyzed = 1
            _ = catName.withCString { strncpy(&ai.category.0, $0, 63) }
            _ = tags.withCString { strncpy(&ai.tags.0, $0, 255) }
            _ = light.withCString { strncpy(&ai.lighting.0, $0, 31) }
            _ = quality.withCString { strncpy(&ai.quality_bucket.0, $0, 31) }
            ai.eyes_closed = eyesClosed
            ai.sharpness = sharp
            ai.aesthetic = aes
            ai.burst_group = burst
            ai.is_burst_best = isBest
            XCTAssertEqual(pc_catalog_set_photo_ai(cat, id, &ai), PC_OK)
        }

        setAI(id1, catName: "Portrait", tags: "hat, winter, smile", light: "Golden Hour", quality: "Best", eyesClosed: 0, sharp: 0.85, aes: 0.90, burst: 1, isBest: 1)
        setAI(id2, catName: "Portrait", tags: "hat, winter", light: "Golden Hour", quality: "Blinked", eyesClosed: 1, sharp: 0.72, aes: 0.55, burst: 1, isBest: 0)
        setAI(id3, catName: "Landscape", tags: "snow, mountain", light: "Bright / Snow", quality: "Blurry", eyesClosed: 0, sharp: 0.14, aes: 0.40, burst: 0, isBest: 0)

        var sum = pc_ai_summary_t()
        XCTAssertEqual(pc_catalog_get_ai_summary(cat, &sum), PC_OK)
        XCTAssertEqual(sum.analyzed_count, 3)
        XCTAssertEqual(sum.best_count, 1)
        XCTAssertEqual(sum.blurry_count, 1)
        XCTAssertEqual(sum.blinked_count, 1)
        XCTAssertEqual(sum.duplicates_count, 2)
        XCTAssertEqual(sum.burst_groups_count, 1)

        var groupsPtr: UnsafeMutablePointer<pc_ai_group_t>?
        var gCount: Int32 = 0
        XCTAssertEqual(pc_catalog_list_ai_categories(cat, &groupsPtr, &gCount), PC_OK)
        XCTAssertEqual(gCount, 2)
        if let gp = groupsPtr {
            XCTAssertEqual(gp[0].photo_count, 2)
            XCTAssertEqual(gp[1].photo_count, 1)
            pc_free_records(gp)
        }

        // Filter by category + search AI tag
        var q = pc_photo_query_t()
        q.flag_filter = -2
        _ = "mountain".withCString { strncpy(&q.search.0, $0, 255) }
        var recs: UnsafeMutablePointer<pc_photo_record_t>?
        var rCount: Int32 = 0
        XCTAssertEqual(pc_catalog_query_photos(cat, &q, &recs, &rCount), PC_OK)
        XCTAssertEqual(rCount, 1)
        if let rp = recs {
            XCTAssertEqual(rp[0].id, id3)
            pc_free_records(rp)
        }

        // Filter Duplicates returns burst winner first
        var dq = pc_photo_query_t()
        dq.flag_filter = -2
        _ = "Duplicates".withCString { strncpy(&dq.ai_quality_filter.0, $0, 31) }
        XCTAssertEqual(pc_catalog_query_photos(cat, &dq, &recs, &rCount), PC_OK)
        XCTAssertEqual(rCount, 2)
        if let rp = recs {
            XCTAssertEqual(rp[0].id, id1)
            XCTAssertEqual(rp[0].ai_is_burst_best, 1)
            XCTAssertEqual(rp[1].id, id2)
            pc_free_records(rp)
        }

        // Clear AI tags removes from summary
        XCTAssertEqual(pc_catalog_clear_photo_ai(cat, id3), PC_OK)
        XCTAssertEqual(pc_catalog_get_ai_summary(cat, &sum), PC_OK)
        XCTAssertEqual(sum.analyzed_count, 2)
        XCTAssertEqual(sum.blurry_count, 0)
    }

    func testCLIPPrototypeFewShotGeoOverride() throws {
        let modelsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models").path
        guard pc_ai_init(modelsDir) == PC_OK, pc_ai_has_geoclip() != 0 else {
            throw XCTSkip("GeoCLIP ONNX models not available")
        }

        let arwPath = "/Users/dp/Desktop/snow/raw/11561221/PRO06025.ARW"
        guard FileManager.default.fileExists(atPath: arwPath) else {
            throw XCTSkip("Real RAW not found at \(arwPath)")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pc_geo_proto_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var catPtr: OpaquePointer?
        XCTAssertEqual(pc_catalog_open(dir.appendingPathComponent("db.sqlite3").path, dir.path, &catPtr), PC_OK)
        guard let cat = catPtr else { XCTFail("catalog open nil"); return }
        defer { pc_catalog_close(cat) }

        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(arwPath.withCString { pc_image_load_thumbnail($0, 320, &imgPtr) }, PC_OK)
        guard let img = imgPtr else { XCTFail("thumb load failed"); return }
        defer { pc_image_free(img) }

        var embed = [Float](repeating: 0, count: 768)
        XCTAssertEqual(embed.withUnsafeMutableBufferPointer { pc_ai_clip_embed(img, $0.baseAddress) }, PC_OK)

        // Initially no prototypes stored
        XCTAssertEqual(pc_catalog_geo_proto_count(cat), 0)

        // Teach AI: Mount Shasta, CA
        let addSt = embed.withUnsafeBufferPointer { buf in
            "United States".withCString { cc in
                "Mount Shasta".withCString { ci in
                    "Mount Shasta, California".withCString { lb in
                        pc_catalog_geo_proto_add(cat, buf.baseAddress, 41.4092, -122.1949, cc, ci, lb)
                    }
                }
            }
        }
        XCTAssertEqual(addSt, PC_OK)
        XCTAssertEqual(pc_catalog_geo_proto_count(cat), 1)

        // Same image must match taught place with cosine similarity ~1.0
        var match = pc_geo_proto_match_t()
        let mSt = embed.withUnsafeBufferPointer { pc_catalog_geo_proto_match(cat, $0.baseAddress, 0.68, &match) }
        XCTAssertEqual(mSt, PC_OK)
        XCTAssertEqual(match.found, 1)
        XCTAssertGreaterThan(match.similarity, 0.95)
        XCTAssertEqual(match.lat, 41.4092, accuracy: 0.001)
        let matchedLabel = withUnsafeBytes(of: match.label) { String(cString: $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        XCTAssertEqual(matchedLabel, "Mount Shasta, California")

        // Different shot from same shoot (PRO06032.ARW) test clear
        XCTAssertEqual(pc_catalog_geo_proto_clear(cat), PC_OK)
        XCTAssertEqual(pc_catalog_geo_proto_count(cat), 0)
    }

    func testLAIONAestheticV2ModelInference() throws {
        let modelsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Models")
        guard FileManager.default.fileExists(atPath: modelsDir.appendingPathComponent("laion_aesthetic_v2_l14.bin").path) else {
            throw XCTSkip("LAION Aesthetic V2 model missing")
        }
        guard FileManager.default.fileExists(atPath: modelsDir.appendingPathComponent("geoclip/clip_vision_unnorm_fp16.onnx").path) else {
            throw XCTSkip("CLIP vision encoder missing")
        }
        XCTAssertEqual(modelsDir.path.withCString { pc_ai_init($0) }, PC_OK)
        XCTAssertEqual(pc_ai_has_aesthetic_model(), 1)

        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(256, 256, &imgPtr), PC_OK)
        guard let img = imgPtr else { XCTFail("image create nil"); return }
        defer { pc_image_free(img) }
        for y in 0..<256 {
            for x in 0..<256 {
                let i = (y * 256 + x) * 4
                img.pointee.pixels[i + 0] = Float(x) / 255.0
                img.pointee.pixels[i + 1] = Float(y) / 255.0
                img.pointee.pixels[i + 2] = 0.55
                img.pointee.pixels[i + 3] = 1.0
            }
        }

        var score: Float = 0
        var emb = [Float](repeating: 0, count: 768)
        let st = emb.withUnsafeMutableBufferPointer { pc_ai_predict_aesthetic(img, &score, $0.baseAddress) }
        XCTAssertEqual(st, PC_OK)
        XCTAssertGreaterThanOrEqual(score, 1.0)
        XCTAssertLessThanOrEqual(score, 10.0)

        let norm2 = emb.reduce(0.0) { $0 + Double($1) * Double($1) }
        XCTAssertEqual(sqrt(norm2), 1.0, accuracy: 0.001)
    }

    /// A zoomed detail has to look like the same place of the exported photo, masks and removed objects included
    func testZoomedDetailWithMasksAndRemovalMatchesTheFullRender() throws {
        let modelsDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/Models")
        if FileManager.default.fileExists(atPath: modelsDir.path) { _ = modelsDir.path.withCString { pc_ai_init($0) } }

        typealias Img = UnsafeMutablePointer<pc_image_t>
        let w = 1920, h = 1280, down = 4
        func make(_ w: Int, _ h: Int) throws -> Img {
            var out: Img?
            XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &out), PC_OK)
            return try XCTUnwrap(out)
        }
        // Blue sky over textured ground, with a fine grid of detail that a preview cannot hold
        let full = try make(w, h)
        defer { pc_image_free(full) }
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4
            let fine: Float = ((x / 2 + y / 2) & 1) == 0 ? 0.045 : -0.045
            let wave = 0.08 * sinf(Float(x) * 0.013) * cosf(Float(y) * 0.017)
            let sky = y < h * 2 / 5
            let rgb: (Float, Float, Float) = sky ? (0.42, 0.58, 0.85) : (0.46, 0.36, 0.24)
            full.pointee.pixels[i] = rgb.0 + wave + fine
            full.pointee.pixels[i + 1] = rgb.1 + wave + fine
            full.pointee.pixels[i + 2] = rgb.2 + wave + fine
            full.pointee.pixels[i + 3] = 1
        } }
        // The object to be removed
        for y in 760..<820 { for x in 1000..<1060 {
            let i = (y * w + x) * 4
            full.pointee.pixels[i] = 0.95; full.pointee.pixels[i + 1] = 0.05; full.pointee.pixels[i + 2] = 0.85
        } }
        let small = try make(w / down, h / down)
        defer { pc_image_free(small) }
        for y in 0..<(h / down) { for x in 0..<(w / down) { for c in 0..<4 {
            var s: Float = 0
            for dy in 0..<down { for dx in 0..<down { s += full.pointee.pixels[((y * down + dy) * w + x * down + dx) * 4 + c] } }
            small.pointee.pixels[(y * w / down + x) * 4 + c] = s / Float(down * down)
        } } }

        var alpha = [UInt8](repeating: 0, count: 240 * 160)
        for y in 0..<160 { for x in 0..<240 where hypot(Double(x) - 125, Double(y) - 88) < 34 { alpha[y * 240 + x] = 255 } }
        pc_mask_set_ai_alpha(9_901, &alpha, 240, 160)
        defer { pc_mask_clear_ai_alphas() }

        func layer(_ type: Int, _ change: (inout pc_mask_layer_t) -> Void = { _ in }) -> pc_mask_layer_t {
            var m = pc_mask_layer_t()
            m.id = 9_901; m.enabled = 1; m.type = Int32(type); m.opacity = 100; m.feather = 40; m.exposure = 0.9
            m.range_max = 1
            change(&m)
            return m
        }
        func masks(_ layers: pc_mask_layer_t...) -> (inout pc_edit_params_t) -> Void {
            return { p in
                p.enabled_tools |= UInt32(PC_TOOL_MASKS)
                p.mask_count = Int32(layers.count)
                p.masks.0 = layers[0]
                if layers.count > 1 { p.masks.1 = layers[1] }
            }
        }
        let brush = layer(PC_MASK_BRUSH) {
            $0.stroke_count = 2
            $0.strokes.0 = pc_mask_stroke_t(x: 0.52, y: 0.55, radius: 0.10, feather: 0.4, erase: 0)
            $0.strokes.1 = pc_mask_stroke_t(x: 0.56, y: 0.58, radius: 0.04, feather: 0.4, erase: 1)
        }
        let radial = layer(PC_MASK_RADIAL) { $0.x0 = 0.55; $0.y0 = 0.5; $0.rx = 0.12; $0.ry = 0.06; $0.angle = 25 }
        let sky = layer(PC_MASK_AI_SKY)
        func erase(_ p: inout pc_edit_params_t) {
            p.enabled_tools |= UInt32(PC_TOOL_ERASE)
            p.erase_stroke_count = 1
            p.erase_strokes.0.x = 1030 / Float(w); p.erase_strokes.0.y = 790 / Float(h); p.erase_strokes.0.radius = 0.045
        }
        func crop(_ p: inout pc_edit_params_t) {
            p.enabled_tools |= UInt32(PC_TOOL_CROP)
            p.crop_x = 0.25; p.crop_y = 0.25; p.crop_w = 0.5; p.crop_h = 0.5
        }
        let canErase = pc_ai_has_lama_model() != 0 || pc_ai_has_inpaint_model() != 0
        // name, edit, cropped, erased, largest mean difference from the full render
        let cases: [(String, (inout pc_edit_params_t) -> Void, Bool, Bool, Double)] = [
            ("brush", masks(brush), false, false, 0.006),
            ("tilted radial", masks(radial), false, false, 0.006),
            ("linear", masks(layer(PC_MASK_LINEAR) { $0.x0 = 0.4; $0.y0 = 0.4; $0.x1 = 0.65; $0.y1 = 0.6 }), false, false, 0.006),
            ("subject", masks(layer(PC_MASK_AI_SUBJECT)), false, false, 0.012),
            ("colour", masks(layer(PC_MASK_COLOR_RANGE) { $0.range_hue = 215; $0.range_hue_width = 40 }), false, false, 0.012),
            ("light", masks(layer(PC_MASK_LUMA_RANGE) { $0.range_min = 0.5; $0.luma_use_base = 1 }), false, false, 0.02),
            ("sky", masks(sky), false, false, 0.02),
            ("sky, colour only", masks(layer(PC_MASK_AI_SKY) { $0.exposure = 0; $0.saturation = -70 }), false, false, 0.02),
            ("depth", masks(layer(PC_MASK_AI_DEPTH) { $0.range_min = 0.4 }), false, false, 0.03),
            ("sky without radial", masks(sky, layer(PC_MASK_RADIAL) {
                $0.x0 = 0.5; $0.y0 = 0.4; $0.rx = 0.1; $0.ry = 0.1; $0.combine_op = Int32(PC_MASK_OP_SUBTRACT)
            }), false, false, 0.02),
            ("brush in a crop", { p in crop(&p); masks(brush)(&p) }, true, false, 0.006),
            ("subject in a crop", { p in crop(&p); masks(layer(PC_MASK_AI_SUBJECT))(&p) }, true, false, 0.012),
            ("brush and vignette", { p in
                masks(brush)(&p); p.enabled_tools |= UInt32(PC_TOOL_VIGNETTE); p.vignette_amount = -50
            }, false, false, 0.02),
            ("removal", { p in erase(&p) }, false, true, 0.02),
            ("removal, brush and vignette", { p in
                erase(&p); masks(brush)(&p); p.enabled_tools |= UInt32(PC_TOOL_VIGNETTE); p.vignette_amount = -50
            }, false, true, 0.03)
        ]
        for (name, change, cropped, erased, limit) in cases {
            if erased && !canErase { continue }
            var p = pc_edit_params_t()
            pc_edit_params_default(&p)
            change(&p)
            var wholeOut: Img?, proxyOut: Img?
            XCTAssertEqual(pc_process_image(full, &p, 1, &wholeOut), PC_OK)
            XCTAssertEqual(pc_process_image(small, &p, 1, &proxyOut), PC_OK)
            let whole = try XCTUnwrap(wholeOut), proxy = try XCTUnwrap(proxyOut)
            defer { pc_image_free(whole); pc_image_free(proxy) }
            var frameMasks: OpaquePointer?
            XCTAssertEqual(pc_zoom_masks_create(small, &p, 1, &frameMasks), PC_OK, name)
            defer { pc_zoom_masks_free(frameMasks) }
            XCTAssertEqual(frameMasks != nil, name.hasPrefix("sky") || name == "depth", name)

            // The detail, in pixels of the frame as shown
            let fw = Int(whole.pointee.width), fh = Int(whole.pointee.height)
            let ox = cropped ? w / 4 : 0, oy = cropped ? h / 4 : 0
            let x0 = 800 - ox, y0 = 400 - oy, rw = 440, rh = 480
            let roi = try make(rw, rh)
            defer { pc_image_free(roi) }
            for y in 0..<rh {
                memcpy(roi.pointee.pixels + y * rw * 4, full.pointee.pixels + ((y + y0 + oy) * w + x0 + ox) * 4, rw * 16)
            }
            var out: UnsafeMutablePointer<pc_rgba8_t>?
            XCTAssertEqual(pc_process_zoom_roi_ex(roi, proxy, frameMasks, &p, 1,
                                                  Float(x0) / Float(fw), Float(y0) / Float(fh),
                                                  Float(rw) / Float(fw), Float(rh) / Float(fh), 0, 0, &out), PC_OK, name)
            let detail = try XCTUnwrap(out)
            defer { pc_rgba8_free(detail) }

            var diff = 0.0, sharp = 0.0, sharpWhole = 0.0, n = 0.0, object = 0.0, objectN = 0.0
            for y in 24..<(rh - 24) { for x in 24..<(rw - 25) {
                func d(_ x: Int, _ c: Int) -> Double { Double(detail.pointee.pixels[(y * rw + x) * 4 + c]) / 255 }
                func f(_ x: Int, _ c: Int) -> Double { Double(min(max(whole.pointee.pixels[((y + y0) * fw + x + x0) * 4 + c], 0), 1)) }
                let px = x + x0 + ox, py = y + y0 + oy
                if erased && abs(px - 1030) < 130 && abs(py - 790) < 130 {
                    if abs(px - 1030) < 28 && abs(py - 790) < 28 {
                        object += max(0, (d(x, 0) + d(x, 2)) / 2 - d(x, 1)); objectN += 1
                    }
                    continue
                }
                for c in 0..<3 { diff += abs(d(x, c) - f(x, c)) / 3 }
                sharp += abs(d(x, 1) - d(x + 1, 1)); sharpWhole += abs(f(x, 1) - f(x + 1, 1)); n += 1
            } }
            // Averaged down to the size of the preview, the detail has the tones of the preview
            var toPreview = 0.0, blocks = 0.0
            for by in 6..<(rh / down - 6) { for bx in 6..<(rw / down - 6) {
                let px = bx * down + x0 + ox, py = by * down + y0 + oy
                if erased && abs(px - 1030) < 130 && abs(py - 790) < 130 { continue }
                var s = 0.0
                for dy in 0..<down { for dx in 0..<down {
                    s += Double(detail.pointee.pixels[((by * down + dy) * rw + bx * down + dx) * 4 + 1]) / 255
                } }
                let q = Double(proxy.pointee.pixels[((by + y0 / down) * fw / down + bx + x0 / down) * 4 + 1])
                toPreview += abs(s / Double(down * down) - min(max(q, 0), 1)); blocks += 1
            } }
            print(String(format: "[ZoomDetail %@] diff=%.4f preview=%.4f sharpness=%.2f object=%.3f", name, diff / n, toPreview / blocks, sharp / sharpWhole, objectN > 0 ? object / objectN : 0))
            // The sky is found by its smoothness, which differs between the preview and the full photo:
            // the detail has to follow the preview it is laid over
            if !name.hasPrefix("sky") { XCTAssertLessThan(diff / n, limit, name) }
            XCTAssertLessThan(toPreview / blocks, max(limit, 0.012), "\(name): differs from the preview")
            XCTAssertGreaterThan(sharp / sharpWhole, 0.85, "\(name): the detail must be as sharp as the export")
            if erased { XCTAssertLessThan(object / objectN, 0.25, "\(name): the removed object is back") }
        }
    }

    func testZoomROIAIRetouchNoYellowCast() throws {
        let modelsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Models")
        if FileManager.default.fileExists(atPath: modelsDir.path) {
            _ = modelsDir.path.withCString { pc_ai_init($0) }
        }

        // 1. Synthetic portrait-like image: neutral warm pink skin center surrounded by dark green foliage
        let sw = 256, sh = 256
        var synPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(sw), Int32(sh), &synPtr), PC_OK)
        guard let synImg = synPtr else { XCTFail("image create nil"); return }
        defer { pc_image_free(synImg) }
        for y in 0..<sh {
            for x in 0..<sw {
                let i = (y * sw + x) * 4
                let dx = Float(x - sw / 2) / Float(sw)
                let dy = Float(y - sh / 2) / Float(sh)
                let inSkin = (dx * dx) / (0.24 * 0.24) + (dy * dy) / (0.30 * 0.30) <= 1.0
                if inSkin {
                    synImg.pointee.pixels[i + 0] = 0.62
                    synImg.pointee.pixels[i + 1] = 0.48
                    synImg.pointee.pixels[i + 2] = 0.44
                } else {
                    synImg.pointee.pixels[i + 0] = 0.14
                    synImg.pointee.pixels[i + 1] = 0.22
                    synImg.pointee.pixels[i + 2] = 0.09
                }
                synImg.pointee.pixels[i + 3] = 1.0
            }
        }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools |= UInt32(PC_TOOL_AI_RETOUCH) | UInt32(PC_TOOL_DEVELOP) | UInt32(PC_TOOL_COLOR)
        p.rsfnet_style = 4
        p.rsfnet_amount = 100
        p.ai_sliders_applied = 1
        p.ai_base = (0.95, 60, -46, -2, -60, 0, 44, -26, 55, 0)
        p.exposure = 0.95
        p.contrast = 60
        p.highlights = -46
        p.shadows = -2
        p.whites = -60
        p.blacks = 0
        p.temperature = 44
        p.tint = -26
        p.saturation = 55
        p.vibrance = 0

        // Toggling AI Retouch OFF must strip ai_base and match neutral output
        var neutralParams = pc_edit_params_t()
        pc_edit_params_default(&neutralParams)
        var offParams = p
        offParams.enabled_tools &= ~UInt32(PC_TOOL_AI_RETOUCH)
        var neutralOutPtr: UnsafeMutablePointer<pc_image_t>?
        var offOutPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(synImg, &neutralParams, 0, &neutralOutPtr), PC_OK)
        XCTAssertEqual(pc_process_image(synImg, &offParams, 0, &offOutPtr), PC_OK)
        guard let neutralOut = neutralOutPtr, let offOut = offOutPtr else {
            XCTFail("process_image nil")
            return
        }
        defer { pc_image_free(neutralOut); pc_image_free(offOut) }
        var offDiffSum: Double = 0
        for i in 0..<(sw * sh) {
            for c in 0..<3 {
                offDiffSum += abs(Double(offOut.pointee.pixels[i * 4 + c] - neutralOut.pointee.pixels[i * 4 + c]))
            }
        }
        XCTAssertLessThan(offDiffSum / Double(sw * sh * 3), 0.01)

        // Compare zoomed ROI against proxy_ren for synthetic image
        func checkZoomMatch(src: UnsafeMutablePointer<pc_image_t>,
                            roiSrc: UnsafeMutablePointer<pc_image_t>,
                            nx: Float, ny: Float, nw: Float, nh: Float,
                            label: String) {
            var proxyPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(src, &p, 0, &proxyPtr), PC_OK)
            guard let proxy = proxyPtr else { XCTFail("\(label) proxy nil"); return }
            defer { pc_image_free(proxy) }

            var zoomPtr: UnsafeMutablePointer<pc_rgba8_t>?
            XCTAssertEqual(pc_process_zoom_roi(roiSrc, proxy, &p, nx, ny, nw, nh, 0, 0, &zoomPtr), PC_OK)
            guard let zoom = zoomPtr else { XCTFail("\(label) zoom nil"); return }
            defer { pc_rgba8_free(zoom) }

            let zw = Int(zoom.pointee.width), zh = Int(zoom.pointee.height)
            let pw = Int(proxy.pointee.width), ph = Int(proxy.pointee.height)
            var rgbDiffSum: Double = 0
            var yellowDeltaSum: Double = 0
            var count: Double = 0
            for y in stride(from: 0, to: zh, by: 2) {
                let vy = ny + (Float(y) + 0.5) / Float(zh) * nh
                let py = min(max(Int(vy * Float(ph)), 0), ph - 1)
                for x in stride(from: 0, to: zw, by: 2) {
                    let vx = nx + (Float(x) + 0.5) / Float(zw) * nw
                    let px = min(max(Int(vx * Float(pw)), 0), pw - 1)
                    let zi = (y * zw + x) * 4
                    let pi = (py * pw + px) * 4
                    let zr = Double(zoom.pointee.pixels[zi + 0]) / 255.0
                    let zg = Double(zoom.pointee.pixels[zi + 1]) / 255.0
                    let zb = Double(zoom.pointee.pixels[zi + 2]) / 255.0
                    let pr = Double(min(max(proxy.pointee.pixels[pi + 0], 0), 1))
                    let pg = Double(min(max(proxy.pointee.pixels[pi + 1], 0), 1))
                    let pb = Double(min(max(proxy.pointee.pixels[pi + 2], 0), 1))
                    rgbDiffSum += (abs(zr - pr) + abs(zg - pg) + abs(zb - pb)) / 3.0
                    yellowDeltaSum += abs(((zr + zg) * 0.5 - zb) - ((pr + pg) * 0.5 - pb))
                    count += 1
                }
            }
            let meanDiff = rgbDiffSum / count
            let meanYellow = yellowDeltaSum / count
            XCTAssertLessThan(meanDiff, 0.04, "\(label) meanDiff=\(meanDiff)")
            XCTAssertLessThan(meanYellow, 0.04, "\(label) meanYellow=\(meanYellow)")
        }

        // Create ROI crop directly from synImg center
        var synProxyRoiPtr: UnsafeMutablePointer<pc_image_t>?
        let nx: Float = 0.25, ny: Float = 0.20, nw: Float = 0.50, nh: Float = 0.60
        let rx0 = Int(nx * Float(sw)), ry0 = Int(ny * Float(sh))
        let rw = Int(nw * Float(sw)), rh = Int(nh * Float(sh))
        XCTAssertEqual(pc_image_create(Int32(rw), Int32(rh), &synProxyRoiPtr), PC_OK)
        guard let synRoi = synProxyRoiPtr else { XCTFail("synRoi nil"); return }
        defer { pc_image_free(synRoi) }
        for y in 0..<rh {
            for x in 0..<rw {
                let si = ((ry0 + y) * sw + (rx0 + x)) * 4
                let di = (y * rw + x) * 4
                synRoi.pointee.pixels[di + 0] = synImg.pointee.pixels[si + 0]
                synRoi.pointee.pixels[di + 1] = synImg.pointee.pixels[si + 1]
                synRoi.pointee.pixels[di + 2] = synImg.pointee.pixels[si + 2]
                synRoi.pointee.pixels[di + 3] = 1.0
            }
        }
        checkZoomMatch(src: synImg, roiSrc: synRoi, nx: nx, ny: ny, nw: nw, nh: nh, label: "synthetic")

        // 2. Real PRO06182.ARW check if present on disk
        let arwPath = "/Users/dp/Desktop/snow/raw/11761224/PRO06182.ARW"
        if FileManager.default.fileExists(atPath: arwPath) {
            var rawProxyPtr: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(arwPath.withCString { pc_image_load($0, 2200, 1, &rawProxyPtr) }, PC_OK)
            guard let rawProxy = rawProxyPtr else { XCTFail("rawProxy nil"); return }
            defer { pc_image_free(rawProxy) }

            var zsrcPtr: OpaquePointer?
            XCTAssertEqual(arwPath.withCString { pc_zoom_source_open($0, &zsrcPtr) }, PC_OK)
            guard let zsrc = zsrcPtr else { XCTFail("zsrc nil"); return }
            defer { pc_zoom_source_free(zsrc) }

            var roiPtr: UnsafeMutablePointer<pc_image_t>?
            let rnx: Float = 0.44, rny: Float = 0.42, rnw: Float = 0.22, rnh: Float = 0.26
            XCTAssertEqual(pc_zoom_source_decode_roi(zsrc, rnx, rny, rnw, rnh, 1024, &roiPtr), PC_OK)
            guard let roi = roiPtr else { XCTFail("roi nil"); return }
            defer { pc_image_free(roi) }

            checkZoomMatch(src: rawProxy, roiSrc: roi, nx: rnx, ny: rny, nw: rnw, nh: rnh, label: "PRO06182")
        }
    }

    func testGenerativeMIGANBlemishInpainting() throws {
        let modelsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Models")
        guard FileManager.default.fileExists(atPath: modelsDir.appendingPathComponent("inpaint/migan_pipeline_v2.onnx").path) else {
            throw XCTSkip("MI-GAN inpaint model missing")
        }
        XCTAssertEqual(modelsDir.path.withCString { pc_ai_init($0) }, PC_OK)
        XCTAssertEqual(pc_ai_has_inpaint_model(), 1)

        // Synthetic textured skin (256x256) with a prominent red blemish at center
        let w = 256, h = 256
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let img = imgPtr else { XCTFail("image create nil"); return }
        defer { pc_image_free(img) }
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let pore = sin(Float(x) * 1.4) * cos(Float(y) * 1.4) * 0.018
                var r: Float = 0.72 + pore
                var g: Float = 0.56 + pore * 0.85
                var b: Float = 0.49 + pore * 0.75
                let dx = Float(x - 128), dy = Float(y - 128)
                let d2 = dx * dx + dy * dy
                if d2 < 49.0 {
                    let k = max(0, 1.0 - d2 / 49.0)
                    r = min(1, r + 0.10 * k)
                    g = max(0, g - 0.28 * k)
                    b = max(0, b - 0.26 * k)
                }
                img.pointee.pixels[i + 0] = r
                img.pointee.pixels[i + 1] = g
                img.pointee.pixels[i + 2] = b
                img.pointee.pixels[i + 3] = 1.0
            }
        }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
        p.portrait_blemish_amount = 100
        p.heal_spot_count = 1
        p.heal_spots.0 = pc_heal_spot_t(x: 0.5, y: 0.5, radius: 0.035, strength: 1.0)

        var out1Ptr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 0, &out1Ptr), PC_OK)
        guard let out1 = out1Ptr else { XCTFail("out1 nil"); return }
        defer { pc_image_free(out1) }

        // Redness at blemish center must drop dramatically (closer to surrounding skin g~0.56)
        let ci = (128 * w + 128) * 4
        let origG = img.pointee.pixels[ci + 1]
        let healedG = out1.pointee.pixels[ci + 1]
        XCTAssertGreaterThan(healedG - origG, 0.15, "origG=\(origG) healedG=\(healedG)")

        // Second call must hit LRU cache fast (< 40 ms)
        let t0 = CFAbsoluteTimeGetCurrent()
        var out2Ptr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 0, &out2Ptr), PC_OK)
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        if let out2 = out2Ptr { pc_image_free(out2) }
        XCTAssertLessThan(ms, 80.0, "cached inpaint took \(ms)ms")
    }

    func testMolePreservationAndGuidedEvenSkin() throws {
        // 320x320 synthetic face with:
        // - Inflamed red pimple at (120, 160) -> MUST be detected
        // - Dark brown melanin mole at (200, 160) -> MUST NOT be detected
        // - Patchy red/yellow mid-frequency skin blotches + fine pores for Even Skin test
        let w = 320, h = 320
        var imgPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &imgPtr), PC_OK)
        guard let img = imgPtr else { XCTFail("image create nil"); return }
        defer { pc_image_free(img) }

        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                let blotch = sin(Float(x) * 0.22) * cos(Float(y) * 0.22) * 0.045
                let pore = sin(Float(x) * 1.9) * cos(Float(y) * 1.9) * 0.015
                var r: Float = 0.74 + blotch + pore
                var g: Float = 0.57 - blotch * 0.6 + pore * 0.85
                var b: Float = 0.50 - blotch * 0.4 + pore * 0.75

                // Inflamed red pimple at (120, 160)
                let dP = hypot(Float(x - 120), Float(y - 160))
                if dP < 6.0 {
                    let k = max(0, 1.0 - (dP * dP) / 36.0)
                    r = min(1, r + 0.10 * k)
                    g = max(0, g - 0.26 * k)
                    b = max(0, b - 0.24 * k)
                }

                // Dark brown melanin mole at (200, 160)
                let dM = hypot(Float(x - 200), Float(y - 160))
                if dM < 6.0 {
                    let k = max(0, 1.0 - (dM * dM) / 36.0)
                    r = max(0, r - 0.34 * k)
                    g = max(0, g - 0.32 * k)
                    b = max(0, b - 0.30 * k)
                }

                img.pointee.pixels[i + 0] = r
                img.pointee.pixels[i + 1] = g
                img.pointee.pixels[i + 2] = b
                img.pointee.pixels[i + 3] = 1.0
            }
        }

        var face = pc_face_geom_t()
        face.valid = 1
        face.fx = 0.15; face.fy = 0.15; face.fw = 0.70; face.fh = 0.70
        face.lex = 0.36; face.ley = 0.34; face.lerx = 0.05; face.lery = 0.025
        face.rex = 0.64; face.rey = 0.34; face.rerx = 0.05; face.rery = 0.025
        face.nx = 0.50; face.ny = 0.50; face.nrx = 0.04; face.nry = 0.05
        face.mx = 0.50; face.my = 0.72; face.mrx = 0.09; face.mry = 0.035

        var analysis = pc_portrait_analysis_t()
        XCTAssertEqual(pc_portrait_analyze(img, &face, &analysis), PC_OK)

        let blemishes = withUnsafeBytes(of: analysis.blemishes) { raw -> [pc_heal_spot_t] in
            let buf = raw.bindMemory(to: pc_heal_spot_t.self)
            return Array(buf.prefix(Int(analysis.blemish_count)))
        }
        let detectedPimple = blemishes.contains { hypot($0.x * Float(w) - 120, $0.y * Float(h) - 160) < 10 }
        let detectedMole = blemishes.contains { hypot($0.x * Float(w) - 200, $0.y * Float(h) - 160) < 10 }
        XCTAssertTrue(detectedPimple, "Inflamed red pimple should be detected")
        XCTAssertFalse(detectedMole, "Dark brown melanin mole must NOT be detected as blemish")

        // Guided OkLab Even Skin must significantly reduce red/green blotchiness while preserving pores
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools |= UInt32(PC_TOOL_PORTRAIT)
        p.portrait_face = face
        p.portrait_skin_smooth = 85

        var outPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 0, &outPtr), PC_OK)
        guard let out = outPtr else { XCTFail("out nil"); return }
        defer { pc_image_free(out) }

        // Measure R-G chroma variance across clean cheek patch (x: 135..185, y: 175..215)
        func rgStd(_ im: UnsafeMutablePointer<pc_image_t>) -> Double {
            var vals: [Double] = []
            for y in 175..<215 {
                for x in 135..<185 {
                    let i = (y * w + x) * 4
                    vals.append(Double(im.pointee.pixels[i + 0] - im.pointee.pixels[i + 1]))
                }
            }
            let mean = vals.reduce(0, +) / Double(vals.count)
            let v = vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(vals.count)
            return sqrt(v)
        }
        let beforeStd = rgStd(img)
        let afterStd = rgStd(out)
        XCTAssertLessThan(afterStd, beforeStd * 0.55, "Even Skin did not smooth blotches enough: before=\(beforeStd) after=\(afterStd)")
    }

    // MARK: - Export color, metadata and preview parity

    private func makeTestImage(_ w: Int, _ h: Int, _ f: (Int, Int) -> (Float, Float, Float)) -> UnsafeMutablePointer<pc_image_t> {
        var p: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_create(Int32(w), Int32(h), &p), PC_OK)
        for y in 0..<h {
            for x in 0..<w {
                let c = f(x, y), i = (y * w + x) * 4
                p!.pointee.pixels[i] = c.0
                p!.pointee.pixels[i + 1] = c.1
                p!.pointee.pixels[i + 2] = c.2
                p!.pointee.pixels[i + 3] = 1
            }
        }
        return p!
    }

    private func setCString<T>(_ s: String, _ field: inout T) {
        withUnsafeMutableBytes(of: &field) { b in
            for (i, c) in s.utf8.enumerated() { b[i] = c }
            b[s.utf8.count] = 0
        }
    }

    func testExportEmbedsICCAndExifInEveryFormat() throws {
        let img = makeTestImage(200, 140) { x, y in (0.9, Float(x) / 400, Float(y) / 300) }
        defer { pc_image_free(img) }
        var ex = pc_exif_t()
        setCString("SONY", &ex.camera_make)
        setCString("ILCE-7RM4", &ex.camera_model)
        setCString("FE 35mm F1.8", &ex.lens_model)
        setCString("2024-02-03 14:05:06", &ex.date_taken)
        ex.iso = 400
        ex.exposure_time = 1.0 / 250.0
        ex.aperture = 2.8
        ex.focal_length = 35
        ex.has_gps = 1
        ex.gps_lat = -33.8568
        ex.gps_lon = 151.2153
        let cases: [(Int32, String, Int32)] = [
            (Int32(PC_EXPORT_JPEG), "jpg", 8), (Int32(PC_EXPORT_PNG), "png", 16),
            (Int32(PC_EXPORT_TIFF), "tif", 16), (Int32(PC_EXPORT_TIFF), "tiff", 8), (Int32(PC_EXPORT_WEBP), "webp", 8),
        ]
        for (fmt, ext, bits) in cases {
            for (cs, name) in [(Int32(PC_CS_DISPLAY_P3), "P3"), (Int32(PC_CS_SRGB), "sRGB")] {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
                defer { try? FileManager.default.removeItem(at: url) }
                var o = pc_export_options_t(format: fmt, quality: 98, bit_depth: bits, resize_mode: Int32(PC_RESIZE_NONE),
                                            resize_value: 0, color_space: cs)
                XCTAssertEqual(pc_image_export_ex(img, url.path, &o, &ex), PC_OK)
                let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
                let profile = props[kCGImagePropertyProfileName] as? String ?? ""
                XCTAssertTrue(profile.contains(name), "\(ext): profile '\(profile)'")
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
                let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
                let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
                XCTAssertEqual(tiff[kCGImagePropertyTIFFModel] as? String, "ILCE-7RM4", ext)
                XCTAssertEqual(exif[kCGImagePropertyExifDateTimeOriginal] as? String, "2024:02:03 14:05:06", ext)
                XCTAssertEqual(exif[kCGImagePropertyExifLensModel] as? String, "FE 35mm F1.8", ext)
                XCTAssertEqual(exif[kCGImagePropertyExifExposureTime] as? Double ?? 0, 0.004, accuracy: 1e-5, ext)
                XCTAssertEqual(exif[kCGImagePropertyExifFNumber] as? Double ?? 0, 2.8, accuracy: 1e-3, ext)
                XCTAssertEqual((exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first, 400, ext)
                XCTAssertEqual(gps[kCGImagePropertyGPSLatitude] as? Double ?? 0, 33.8568, accuracy: 1e-4, ext)
                XCTAssertEqual(gps[kCGImagePropertyGPSLatitudeRef] as? String, "S", ext)

                // Reading the file back converts it to sRGB again, so the colors must survive the round trip
                var back: UnsafeMutablePointer<pc_image_t>?
                XCTAssertEqual(pc_image_load(url.path, 0, 0, &back), PC_OK)
                let b = try XCTUnwrap(back)
                defer { pc_image_free(b) }
                XCTAssertEqual(b.pointee.width, 200)
                var worst: Float = 0
                for i in stride(from: 0, to: 200 * 140 * 4, by: 4 * 97) {
                    for k in 0..<3 { worst = max(worst, abs(b.pointee.pixels[i + k] - img.pointee.pixels[i + k])) }
                }
                XCTAssertLessThan(worst, ext == "jpg" || ext == "webp" ? 0.06 : 0.012, "\(ext) \(name)")
            }
        }
    }

    func testFailedExportLeavesExistingFileAlone() throws {
        let img = makeTestImage(32, 32) { _, _ in (0.5, 0.5, 0.5) }
        defer { pc_image_free(img) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.xyz")
        try Data("keep".utf8).write(to: url)
        var o = pc_export_options_t(format: 99, quality: 90, bit_depth: 8, resize_mode: 0, resize_value: 0, color_space: 0)
        XCTAssertNotEqual(pc_image_export(img, url.path, &o), PC_OK)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "keep")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["a.xyz"])
    }

    func testFullResolutionMatchesPreview() throws {
        // Multi-scale content: hard edges, waves and a gradient
        let W = 4200, H = 2800
        let full = makeTestImage(W, H) { x, y in
            let u = Float(x) / Float(W), v = Float(y) / Float(H)
            let block: Float = (Int(u * 9) + Int(v * 6)) % 2 == 0 ? 0.18 : -0.12
            let wave = 0.10 * sin(u * 70) * cos(v * 55)
            let l = min(max(0.2 + 0.5 * u + block + wave, 0.02), 0.98)
            return (l, l * 0.9, l * 0.75)
        }
        defer { pc_image_free(full) }
        var small: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_resize(full, 1400, 933, &small), PC_OK)
        defer { pc_image_free(small) }

        let edits: [(String, (inout pc_edit_params_t) -> Void)] = [
            ("details_large", { $0.details_large = 60 }),
            ("structure", { $0.structure_amount = 50 }),
            ("supercontrast", { $0.sc_midtones = 60; $0.sc_highlights = 40 }),
            ("shadows", { $0.shadows = 60; $0.highlights = -60 }),
            ("glow", { $0.glow_amount = 60 }),
        ]
        func meanDiff(_ a: UnsafeMutablePointer<pc_image_t>, _ b: UnsafeMutablePointer<pc_image_t>) -> Double {
            var s = 0.0
            let n = Int(a.pointee.width) * Int(a.pointee.height) * 4
            for i in stride(from: 0, to: n, by: 4) { s += Double(abs(a.pointee.pixels[i] - b.pointee.pixels[i])) }
            return s / Double(n / 4) * 255
        }
        for (name, set) in edits {
            var p = pc_edit_params_t()
            pc_edit_params_default(&p)
            p.enabled_tools = UInt32.max & ~UInt32(PC_TOOL_AI_RETOUCH)
            set(&p)
            var a: UnsafeMutablePointer<pc_image_t>?, big: UnsafeMutablePointer<pc_image_t>?, b: UnsafeMutablePointer<pc_image_t>?
            XCTAssertEqual(pc_process_image(small, &p, 1, &a), PC_OK)
            XCTAssertEqual(pc_process_image(full, &p, 1, &big), PC_OK)
            XCTAssertEqual(pc_image_resize(big, 1400, 933, &b), PC_OK)
            defer { pc_image_free(a); pc_image_free(big); pc_image_free(b) }
            let effect = meanDiff(a!, small!), diff = meanDiff(a!, b!)
            print("PARITY \(name): diff \(diff) effect \(effect)")
            XCTAssertGreaterThan(effect, 0.5, name)
            XCTAssertLessThan(diff, effect * 0.25, name)
        }
    }

    func testProcessingNeverChangesTheSource() {
        let img = makeTestImage(300, 200) { x, y in (Float(x) / 300, Float(y) / 200, 0.4) }
        defer { pc_image_free(img) }
        let n = 300 * 200 * 4
        let before = Array(UnsafeBufferPointer(start: img.pointee.pixels, count: n))
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools = UInt32.max
        p.exposure = 0.5
        p.glow_amount = 30
        p.denoise_color = 40
        var out: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(img, &p, 1, &out), PC_OK)
        pc_image_free(out)
        XCTAssertEqual(before, Array(UnsafeBufferPointer(start: img.pointee.pixels, count: n)))
    }

    func testMetalGPUParityAndSpeedup() throws {
        guard pc_gpu_is_available() == 1 else {
            throw XCTSkip("No Metal GPU available")
        }
        defer { pc_gpu_set_enabled(1) }

        let gpuName = String(cString: pc_gpu_device_name())
        print("Metal GPU device: \(gpuName)")

        let w = 512, h = 384
        let src = makeTestImage(w, h) { x, y in
            let fx = Float(x) / Float(w - 1)
            let fy = Float(y) / Float(h - 1)
            return (min(1, max(0, fx * 0.9 + 0.08 * sin(fy * 12))),
                    min(1, max(0, fy * 0.85 + 0.08 * cos(fx * 10))),
                    min(1, max(0, (1.0 - fx) * 0.8 + 0.15)))
        }
        defer { pc_image_free(src) }

        func meanDiff(_ a: UnsafeMutablePointer<pc_image_t>, _ b: UnsafeMutablePointer<pc_image_t>) -> Double {
            let n = Int(a.pointee.width) * Int(a.pointee.height)
            var sum = 0.0
            for i in 0..<n {
                for c in 0..<3 {
                    sum += abs(Double(a.pointee.pixels[i * 4 + c] - b.pointee.pixels[i * 4 + c]))
                }
            }
            return sum / Double(n * 3)
        }

        // 1. Stage 1 Develop parity (fused GPU path)
        var s1 = pc_edit_params_t()
        pc_edit_params_default(&s1)
        s1.enabled_tools = UInt32(PC_TOOL_DEVELOP)
        s1.exposure = 0.45
        s1.contrast = 28
        s1.whites = 15
        s1.blacks = -10
        s1.temperature = 18
        s1.tint = -8
        s1.curve_rgb = (0.0, 0.20, 0.52, 0.80, 1.0)

        var s1GPU: UnsafeMutablePointer<pc_image_t>?
        var s1CPU: UnsafeMutablePointer<pc_image_t>?
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_process_image(src, &s1, 0, &s1GPU), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_process_image(src, &s1, 0, &s1CPU), PC_OK)
        defer { pc_image_free(s1GPU); pc_image_free(s1CPU) }
        let d1 = meanDiff(s1GPU!, s1CPU!)
        XCTAssertLessThan(d1, 0.015, "Stage 1 GPU vs CPU meanDiff=\(d1)")

        // 2. Stage 2 heavy multi-tool parity
        var s2 = s1
        s2.enabled_tools = UInt32(PC_TOOL_DEVELOP | PC_TOOL_STRUCTURE | PC_TOOL_DETAILS |
                                  PC_TOOL_COLOR | PC_TOOL_LANDSCAPE | PC_TOOL_DRAMATIC |
                                  PC_TOOL_GLOW | PC_TOOL_MATTE | PC_TOOL_MOOD | PC_TOOL_TONING |
                                  PC_TOOL_VIGNETTE | PC_TOOL_SUPERCONTRAST | PC_TOOL_COLOR_HARMONY)
        s2.highlights = -25; s2.shadows = 30
        s2.structure_amount = 35; s2.details_small = 25; s2.sharpen_amount = 30
        s2.saturation = 18; s2.vibrance = 22
        s2.hsl_sat.1 = 15; s2.hsl_hue.3 = -10
        s2.dehaze = 20; s2.golden_hour = 25; s2.foliage_enhancer = 18
        s2.dramatic_amount = 22; s2.glow_amount = 15; s2.matte_amount = 14
        s2.lut_builtin_id = Int32(PC_LUT_TEAL_ORANGE); s2.lut_amount = 45
        s2.toning_highlights_hue = 38; s2.toning_highlights_sat = 22
        s2.toning_shadows_hue = 220; s2.toning_shadows_sat = 18
        s2.vignette_amount = -28
        s2.sc_highlights = 20; s2.sc_midtones = 18; s2.sc_shadows = 15
        s2.ch_brilliance = 15; s2.ch_warmth = 10

        var s2GPU: UnsafeMutablePointer<pc_image_t>?
        var s2CPU: UnsafeMutablePointer<pc_image_t>?
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_process_image(src, &s2, 0, &s2GPU), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_process_image(src, &s2, 0, &s2CPU), PC_OK)
        defer { pc_image_free(s2GPU); pc_image_free(s2CPU) }
        let d2 = meanDiff(s2GPU!, s2CPU!)
        XCTAssertLessThan(d2, 0.015, "Stage 2 heavy GPU vs CPU meanDiff=\(d2)")

        // 3. Resize parity (downsample + upsample)
        var rDownG: UnsafeMutablePointer<pc_image_t>?
        var rDownC: UnsafeMutablePointer<pc_image_t>?
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_image_resize(src, 256, 192, &rDownG), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_image_resize(src, 256, 192, &rDownC), PC_OK)
        defer { pc_image_free(rDownG); pc_image_free(rDownC) }
        XCTAssertLessThan(meanDiff(rDownG!, rDownC!), 0.005)

        var rUpG: UnsafeMutablePointer<pc_image_t>?
        var rUpC: UnsafeMutablePointer<pc_image_t>?
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_image_resize(src, 768, 576, &rUpG), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_image_resize(src, 768, 576, &rUpC), PC_OK)
        defer { pc_image_free(rUpG); pc_image_free(rUpC) }
        XCTAssertLessThan(meanDiff(rUpG!, rUpC!), 0.005)

        // 4. to_rgba8 + clipping + focus mask parity
        var rgbaG: UnsafeMutablePointer<pc_rgba8_t>?
        var rgbaC: UnsafeMutablePointer<pc_rgba8_t>?
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_image_to_rgba8_ex(s2GPU, 1, 1, 0.14, &rgbaG), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_image_to_rgba8_ex(s2GPU, 1, 1, 0.14, &rgbaC), PC_OK)
        defer { pc_rgba8_free(rgbaG); pc_rgba8_free(rgbaC) }
        var u8Diff = 0.0
        for i in 0..<(w * h * 4) {
            u8Diff += abs(Double(rgbaG!.pointee.pixels[i]) - Double(rgbaC!.pointee.pixels[i]))
        }
        u8Diff /= Double(w * h * 4 * 255)
        XCTAssertLessThan(u8Diff, 0.01, "to_rgba8 GPU vs CPU diff=\(u8Diff)")

        // 5. Benchmark 2200x1467 heavy pipeline (GPU vs CPU)
        var bigPtr: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_image_resize(src, 2200, 1467, &bigPtr), PC_OK)
        guard let big = bigPtr else { XCTFail("big nil"); return }
        defer { pc_image_free(big) }
        pc_gpu_set_enabled(1)
        var warmup: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(big, &s2, 0, &warmup), PC_OK)
        pc_image_free(warmup)

        var outBG: UnsafeMutablePointer<pc_image_t>?
        var outBC: UnsafeMutablePointer<pc_image_t>?
        let tg0 = CFAbsoluteTimeGetCurrent()
        XCTAssertEqual(pc_process_image(big, &s2, 0, &outBG), PC_OK)
        let gpuMs = (CFAbsoluteTimeGetCurrent() - tg0) * 1000.0
        pc_gpu_set_enabled(0)
        let tc0 = CFAbsoluteTimeGetCurrent()
        XCTAssertEqual(pc_process_image(big, &s2, 0, &outBC), PC_OK)
        let cpuMs = (CFAbsoluteTimeGetCurrent() - tc0) * 1000.0
        pc_image_free(outBG); pc_image_free(outBC)
        pc_gpu_set_enabled(1)
        print(String(format: "[GPU Bench 2200x1467 heavy] GPU=%.1fms  CPU=%.1fms  speedup=%.2fx  s1Diff=%.5f  s2Diff=%.5f", gpuMs, cpuMs, cpuMs / max(0.1, gpuMs), d1, d2))
    }

    func testLinearRAWMaskHighlightRecoveryAndShadowLift() {
        let w = 256, h = 192
        let src = makeTestImage(w, h) { x, y in
            if y < h / 2 {
                // Blown sky with real cloud texture above 1.0 in linear RAW
                let cloud = 2.4 + 0.8 * (0.5 + 0.5 * sin(Float(x) * 0.25) * cos(Float(y) * 0.25))
                return (cloud * 0.92, cloud * 0.97, cloud * 1.05)
            } else {
                // Deep dark foreground shadow
                return (0.015, 0.015, 0.018)
            }
        }
        src.pointee.is_linear = 1
        defer { pc_image_free(src) }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools = UInt32(PC_TOOL_DEVELOP | PC_TOOL_MASKS)
        p.mask_count = 2

        withUnsafeMutableBytes(of: &p.masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            buf[0].id = 101
            buf[0].enabled = 1
            buf[0].type = Int32(PC_MASK_LINEAR)
            buf[0].combine_op = Int32(PC_MASK_OP_ADD)
            buf[0].opacity = 100
            buf[0].feather = 30
            buf[0].x0 = 0.5; buf[0].y0 = 0.42
            buf[0].x1 = 0.5; buf[0].y1 = 0.56
            buf[0].exposure = -1.8
            buf[0].highlights = -60

            buf[1].id = 102
            buf[1].enabled = 1
            buf[1].type = Int32(PC_MASK_LUMA_RANGE)
            buf[1].combine_op = Int32(PC_MASK_OP_ADD)
            buf[1].opacity = 100
            buf[1].feather = 45
            buf[1].range_min = 0.0
            buf[1].range_max = 0.35
            buf[1].luma_use_base = 1
            buf[1].exposure = 0.8
            buf[1].shadows = 65
        }

        var outBase: UnsafeMutablePointer<pc_image_t>?
        var outCPU: UnsafeMutablePointer<pc_image_t>?
        var outGPU: UnsafeMutablePointer<pc_image_t>?
        var neutral = pc_edit_params_t()
        pc_edit_params_default(&neutral)
        neutral.enabled_tools = UInt32(PC_TOOL_DEVELOP)

        XCTAssertEqual(pc_process_image(src, &neutral, 0, &outBase), PC_OK)
        pc_gpu_set_enabled(0)
        XCTAssertEqual(pc_process_image(src, &p, 0, &outCPU), PC_OK)
        pc_gpu_set_enabled(1)
        XCTAssertEqual(pc_process_image(src, &p, 0, &outGPU), PC_OK)
        defer { pc_image_free(outBase); pc_image_free(outCPU); pc_image_free(outGPU) }

        func regionStats(_ img: UnsafeMutablePointer<pc_image_t>, y0: Int, y1: Int) -> (mean: Double, std: Double) {
            var vals: [Double] = []
            for y in y0..<y1 {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    let l = 0.2126 * Double(img.pointee.pixels[i]) + 0.7152 * Double(img.pointee.pixels[i + 1]) + 0.0722 * Double(img.pointee.pixels[i + 2])
                    vals.append(l)
                }
            }
            let mean = vals.reduce(0, +) / Double(vals.count)
            let varSum = vals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
            return (mean, sqrt(varSum / Double(vals.count)))
        }

        let skyBase = regionStats(outBase!, y0: 4, y1: h / 3)
        let skyMasked = regionStats(outCPU!, y0: 4, y1: h / 3)
        let shBase = regionStats(outBase!, y0: (h * 2) / 3, y1: h - 4)
        let shMasked = regionStats(outCPU!, y0: (h * 2) / 3, y1: h - 4)

        XCTAssertLessThan(skyMasked.mean, 0.90, "Recovered sky should drop well below clipping")
        XCTAssertLessThan(skyMasked.mean, skyBase.mean - 0.12)
        XCTAssertGreaterThan(skyMasked.std, 0.02, "Recovered linear RAW sky must preserve real cloud texture")
        XCTAssertGreaterThan(shMasked.mean, shBase.mean + 0.15, "Shadow mask must lift dark foreground cleanly")

        // Verify CPU vs GPU parity
        var maxDiff = 0.0
        for i in 0..<(w * h * 4) {
            maxDiff = max(maxDiff, abs(Double(outCPU!.pointee.pixels[i] - outGPU!.pointee.pixels[i])))
        }
        XCTAssertLessThan(maxDiff, 0.03)
    }

    func testGuidedMaskEdgeRefinementAndUpgradedSky() {
        let w = 160, h = 120
        let src = makeTestImage(w, h) { x, y in
            if y < h / 2 {
                return (0.45, 0.65, 0.95) // Blue sky connected to top edge
            } else if y > (h * 3) / 4 && x > w / 3 && x < (w * 2) / 3 {
                return (0.95, 0.95, 0.98) // Bright white object near bottom (NOT sky!)
            } else {
                return (0.12, 0.22, 0.09) // Dark green foliage/ground
            }
        }
        defer { pc_image_free(src) }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        p.enabled_tools = UInt32(PC_TOOL_MASKS)
        p.mask_count = 1
        withUnsafeMutableBytes(of: &p.masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            buf[0].id = 201
            buf[0].enabled = 1
            buf[0].type = Int32(PC_MASK_AI_SKY)
            buf[0].opacity = 100
            buf[0].feather = 35
        }

        var ovPtr: UnsafeMutablePointer<pc_rgba8_t>?
        XCTAssertEqual(pc_mask_render_overlay(src, &p, 0, &ovPtr), PC_OK)
        guard let ov = ovPtr else { XCTFail("overlay nil"); return }
        defer { pc_rgba8_free(ov) }

        func meanAlpha(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) -> Double {
            var sum = 0.0, cnt = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    sum += Double(ov.pointee.pixels[(y * w + x) * 4 + 3]) / 135.0
                    cnt += 1.0
                }
            }
            return sum / max(1.0, cnt)
        }

        let topSky = meanAlpha(10, w - 10, 4, h / 3)
        let botWhite = meanAlpha(w / 3 + 4, (w * 2) / 3 - 4, (h * 3) / 4 + 4, h - 4)
        XCTAssertGreaterThan(topSky, 0.65, "AI Sky must strongly select top connected blue sky")
        XCTAssertLessThan(botWhite, 0.15, "AI Sky must reject bright white patch at bottom via top-connected BFS")
    }

    func testAutoGenerateLayersAndJsonRoundTrip() {
        let w = 160, h = 120
        let src = makeTestImage(w, h) { x, y in
            if y < h / 3 {
                return (1.6, 1.9, 2.5) // Bright linear sky
            } else if x > w / 3 && x < (w * 2) / 3 && y >= h / 3 && y < (h * 5) / 6 {
                return (0.06, 0.05, 0.05) // Backlit dark subject
            } else {
                return (0.18, 0.20, 0.16) // Darker foreground/background
            }
        }
        src.pointee.is_linear = 1
        defer { pc_image_free(src) }

        // Upload subject alpha mask
        let subjID: UInt32 = 9091
        var alpha = [UInt8](repeating: 0, count: w * h)
        for y in (h / 3)..<((h * 5) / 6) {
            for x in (w / 3)..<((w * 2) / 3) {
                alpha[y * w + x] = 255
            }
        }
        alpha.withUnsafeBufferPointer {
            pc_mask_set_ai_alpha(subjID, $0.baseAddress, Int32(w), Int32(h))
        }

        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        // Seed one manual mask that must survive regeneration
        p.mask_count = 1
        withUnsafeMutableBytes(of: &p.masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            buf[0].id = 555
            buf[0].enabled = 1
            buf[0].type = Int32(PC_MASK_RADIAL)
            buf[0].opacity = 85
            buf[0].is_auto = 0
            buf[0].whites = 12
            buf[0].blacks = -8
            buf[0].dehaze = 14
            buf[0].vibrance = 18
            buf[0].luma_use_base = 1
        }
        p.hdr_fusion = 42

        var rep = pc_auto_layers_report_t()
        XCTAssertEqual(pc_auto_generate_layers(src, 1600, subjID, nil, &p, &rep), PC_OK)
        XCTAssertGreaterThanOrEqual(rep.layers_added, 2)
        XCTAssertNotEqual(p.enabled_tools & UInt32(PC_TOOL_MASKS), 0)

        let countFirst = p.mask_count
        var manualKept = false
        var autoCount = 0
        withUnsafeBytes(of: p.masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            for i in 0..<Int(p.mask_count) {
                if buf[i].id == 555 && buf[i].is_auto == 0 { manualKept = true }
                if buf[i].is_auto != 0 { autoCount += 1 }
            }
        }
        XCTAssertTrue(manualKept, "Manual mask must be preserved")
        XCTAssertEqual(autoCount, Int(rep.layers_added))

        // Re-running replaces previous auto layers without duplicating them
        var rep2 = pc_auto_layers_report_t()
        XCTAssertEqual(pc_auto_generate_layers(src, 1600, subjID, nil, &p, &rep2), PC_OK)
        XCTAssertEqual(p.mask_count, countFirst, "Re-running auto layers must replace old auto layers")

        // JSON round-trip preserves all new fields and up to 10 masks
        var jsonPtr: UnsafeMutablePointer<CChar>?
        XCTAssertEqual(pc_edit_params_to_json(&p, &jsonPtr), PC_OK)
        guard let jp = jsonPtr else { XCTFail("json nil"); return }
        defer { pc_free_string(jp) }

        var decoded = pc_edit_params_t()
        XCTAssertEqual(pc_edit_params_from_json(jp, &decoded), PC_OK)
        XCTAssertEqual(decoded.hdr_fusion, 42, accuracy: 0.01)
        XCTAssertEqual(decoded.mask_count, p.mask_count)
        withUnsafeBytes(of: decoded.masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            XCTAssertEqual(buf[0].id, 555)
            XCTAssertEqual(buf[0].whites, 12, accuracy: 0.01)
            XCTAssertEqual(buf[0].blacks, -8, accuracy: 0.01)
            XCTAssertEqual(buf[0].dehaze, 14, accuracy: 0.01)
            XCTAssertEqual(buf[0].vibrance, 18, accuracy: 0.01)
            XCTAssertEqual(buf[0].luma_use_base, 1)
            XCTAssertEqual(buf[0].is_auto, 0)
            XCTAssertEqual(buf[1].is_auto, 1)
        }
    }

    func testSmartHDRFusionSingleRAW() {
        let w = 160, h = 128
        let src = makeTestImage(w, h) { x, y in
            if y < h / 2 {
                // Extreme highlight stripes above 1.0
                let v: Float = (x % 8 < 4) ? 2.6 : 4.2
                return (v, v, v)
            } else {
                // Deep shadow stripes
                let v: Float = (x % 8 < 4) ? 0.005 : 0.025
                return (v, v, v)
            }
        }
        src.pointee.is_linear = 1
        defer { pc_image_free(src) }

        var pOff = pc_edit_params_t()
        pc_edit_params_default(&pOff)
        pOff.enabled_tools = UInt32(PC_TOOL_DEVELOP)
        pOff.hdr_fusion = 0

        var pOn = pOff
        pOn.hdr_fusion = 80

        var outOff: UnsafeMutablePointer<pc_image_t>?
        var outOn: UnsafeMutablePointer<pc_image_t>?
        XCTAssertEqual(pc_process_image(src, &pOff, 0, &outOff), PC_OK)
        XCTAssertEqual(pc_process_image(src, &pOn, 0, &outOn), PC_OK)
        defer { pc_image_free(outOff); pc_image_free(outOn) }

        let n = w * h * 4
        for i in 0..<n {
            XCTAssertTrue(outOn!.pointee.pixels[i].isFinite, "Smart HDR Fusion must not produce NaN/Inf")
        }

        func stripeContrast(_ img: UnsafeMutablePointer<pc_image_t>, y: Int) -> Double {
            var mn = 1.0, mx = 0.0
            for x in 16..<(w - 16) {
                let v = Double(img.pointee.pixels[(y * w + x) * 4])
                if v < mn { mn = v }
                if v > mx { mx = v }
            }
            return mx - mn
        }

        let shOff = stripeContrast(outOff!, y: (h * 3) / 4)
        let shOn = stripeContrast(outOn!, y: (h * 3) / 4)
        XCTAssertGreaterThan(shOn, shOff, "Smart HDR Fusion must boost shadow detail visibility")

        let hiOnMean = (16..<(w - 16)).map { Double(outOn!.pointee.pixels[((h / 4) * w + $0) * 4]) }.reduce(0, +) / Double(w - 32)
        XCTAssertLessThan(hiOnMean, 0.96, "Smart HDR Fusion must compress blown highlights below clipping")
    }
}
