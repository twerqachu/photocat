import AppKit
import CoreLocation
import CPhotoCatCore
import Foundation
import ImageIO
import SwiftUI

// MARK: - C String Helpers

func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let ptr = raw.baseAddress!.assumingMemoryBound(to: CChar.self)
        return String(cString: ptr)
    }
}

func writeCString<T>(_ string: String, to tuple: inout T) {
    withUnsafeMutableBytes(of: &tuple) { raw in
        raw.initializeMemory(as: UInt8.self, repeating: 0)
        let bytes = Array(string.utf8)
        let count = min(bytes.count, max(0, raw.count - 1))
        if count > 0 {
            raw.baseAddress!.copyMemory(from: bytes, byteCount: count)
        }
    }
}

func makeCGImage(from rgba8: UnsafePointer<pc_rgba8_t>) -> CGImage? {
    let w = Int(rgba8.pointee.width)
    let h = Int(rgba8.pointee.height)
    guard w > 0, h > 0, let pixels = rgba8.pointee.pixels else { return nil }
    let byteCount = w * h * 4
    let data = Data(bytes: pixels, count: byteCount)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
    return CGImage(
        width: w,
        height: h,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: w * 4,
        space: cs,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

/// Zero-copy CGImage taking ownership of `pc_rgba8_t` (freed automatically when CoreGraphics releases the image).
func makeCGImageOwning(_ rgba8: UnsafeMutablePointer<pc_rgba8_t>) -> CGImage? {
    let w = Int(rgba8.pointee.width)
    let h = Int(rgba8.pointee.height)
    guard w > 0, h > 0, let pixels = rgba8.pointee.pixels else {
        pc_rgba8_free(rgba8)
        return nil
    }
    let byteCount = w * h * 4
    guard let provider = CGDataProvider(
        dataInfo: rgba8,
        data: pixels,
        size: byteCount,
        releaseData: { info, _, _ in
            if let p = info {
                pc_rgba8_free(p.assumingMemoryBound(to: pc_rgba8_t.self))
            }
        }
    ) else {
        pc_rgba8_free(rgba8)
        return nil
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
    return CGImage(
        width: w,
        height: h,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: w * 4,
        space: cs,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

func makeHDRCGImage(from image: ManagedImage) -> CGImage? {
    var f16Ptr: UnsafeMutablePointer<UInt16>?
    var w: Int32 = 0
    var h: Int32 = 0
    guard pc_image_to_rgba16f(image.ptr, &f16Ptr, &w, &h) == PC_OK,
          let buf = f16Ptr, w > 0, h > 0 else {
        return nil
    }
    let byteCount = Int(w) * Int(h) * 8
    guard let provider = CGDataProvider(
        dataInfo: buf,
        data: buf,
        size: byteCount,
        releaseData: { info, _, _ in
            free(info)
        }
    ) else {
        free(buf)
        return nil
    }
    let cs = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.floatComponents.rawValue |
        CGBitmapInfo.byteOrder16Little.rawValue |
        CGImageAlphaInfo.premultipliedLast.rawValue
    )
    return CGImage(
        width: Int(w),
        height: Int(h),
        bitsPerComponent: 16,
        bitsPerPixel: 64,
        bytesPerRow: Int(w) * 8,
        space: cs,
        bitmapInfo: bitmapInfo,
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )
}

// MARK: - Swift Models

enum WorkspaceMode: String, CaseIterable, Identifiable {
    case catalog = "Catalog"
    case edit = "Edit"
    var id: String { rawValue }
}

enum LibraryView: Hashable {
    case all
    case recent
    case favorites
    case raw
    case edited
    case picks
    case rejected
    case folder(String)
    case album(Int64, String)
    case location(String)
    case trip(location: String, startDate: String, endDate: String, title: String)
    case aiCategory(String)
    case aiQuality(String, String)
    case aiLighting(String)

    var title: String {
        switch self {
        case .all: return "All Photos"
        case .recent: return "Recently Added"
        case .favorites: return "Favorites"
        case .raw: return "RAW Photos"
        case .edited: return "Edited"
        case .picks: return "Picks"
        case .rejected: return "Rejected"
        case .folder(let path): return (path as NSString).lastPathComponent
        case .album(_, let name): return name
        case .location(let label): return label
        case .trip(_, _, _, let title): return title
        case .aiCategory(let cat): return cat
        case .aiQuality(_, let title): return title
        case .aiLighting(let light): return light
        }
    }
}

enum SortField: Int, CaseIterable, Identifiable {
    case dateTaken = 1
    case added = 0
    case name = 2
    case rating = 3
    case size = 4

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .added: return "Date Added"
        case .dateTaken: return "Date Taken"
        case .name: return "Filename"
        case .rating: return "Rating"
        case .size: return "File Size"
        }
    }

    var icon: String {
        switch self {
        case .added: return "clock"
        case .dateTaken: return "calendar"
        case .name: return "textformat.abc"
        case .rating: return "star"
        case .size: return "internaldrive"
        }
    }
}

struct SidebarCounts: Equatable {
    var all = 0
    var recent = 0
    var favorites = 0
    var raw = 0
    var edited = 0
    var picks = 0
    var rejected = 0
}

/// Pixel size of an uncropped photo, at any scale
struct PhotoSize: Sendable {
    let width: Int32
    let height: Int32
    init(_ width: Int, _ height: Int) {
        self.width = Int32(clamping: width)
        self.height = Int32(clamping: height)
    }
}

struct PhotoItem: Identifiable, Hashable {
    let id: Int64
    let path: String
    let folderPath: String
    let filename: String
    let formatName: String
    let isRaw: Bool
    let width: Int
    let height: Int
    let fileSize: Int64
    let mtime: Int64
    let cameraMake: String
    let cameraModel: String
    let lensModel: String
    let iso: Int
    let exposureTime: Double
    let aperture: Double
    let focalLength: Double
    let dateTaken: String
    var rating: Int
    var flag: Int
    var isFavorite: Bool
    var isEdited: Bool
    var activePresetID: Int64
    var presetAmount: Float
    let thumbPath: String
    let addedAt: Int64
    var hasGPS: Bool
    var gpsLat: Double
    var gpsLon: Double
    var geoSource: Int
    var geoConfidence: Float
    var locationCountry: String
    var locationCity: String
    var locationLabel: String
    var aiAnalyzed: Bool
    var aiCategory: String
    var aiTags: String
    var aiLighting: String
    var aiFaceCount: Int
    var aiEyesClosed: Bool
    var aiSharpness: Float
    var aiAesthetic: Float
    var aiQualityBucket: String
    var aiBurstGroup: Int
    var aiIsBurstBest: Bool

    var uncroppedSize: PhotoSize { width > 0 && height > 0 ? PhotoSize(width, height) : PhotoSize(3, 2) }
    var parentPhotoID: Int64 = 0
    var copyName: String = ""

    var aiTagList: [String] {
        aiTags
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    init(record r: pc_photo_record_t) {
        id = r.id
        path = cString(r.path)
        folderPath = cString(r.folder_path)
        filename = cString(r.filename)
        formatName = cString(r.format_name)
        isRaw = r.is_raw != 0
        width = Int(r.width)
        height = Int(r.height)
        fileSize = r.file_size
        mtime = r.mtime
        cameraMake = cString(r.camera_make)
        cameraModel = cString(r.camera_model)
        lensModel = cString(r.lens_model)
        iso = Int(r.iso)
        exposureTime = r.exposure_time
        aperture = r.aperture
        focalLength = r.focal_length
        dateTaken = cString(r.date_taken)
        rating = Int(r.rating)
        flag = Int(r.flag)
        isFavorite = r.is_favorite != 0
        isEdited = r.is_edited != 0
        activePresetID = r.active_preset_id
        presetAmount = r.preset_amount
        thumbPath = cString(r.thumb_path)
        addedAt = r.added_at
        hasGPS = r.has_gps != 0
        gpsLat = r.gps_lat
        gpsLon = r.gps_lon
        geoSource = Int(r.geo_source)
        geoConfidence = r.geo_confidence
        locationCountry = cString(r.location_country)
        locationCity = cString(r.location_city)
        locationLabel = cString(r.location_label)
        aiAnalyzed = r.ai_analyzed != 0
        aiCategory = cString(r.ai_category)
        aiTags = cString(r.ai_tags)
        aiLighting = cString(r.ai_lighting)
        aiFaceCount = Int(r.ai_face_count)
        aiEyesClosed = r.ai_eyes_closed != 0
        aiSharpness = r.ai_sharpness
        aiAesthetic = r.ai_aesthetic
        aiQualityBucket = cString(r.ai_quality_bucket)
        aiBurstGroup = Int(r.ai_burst_group)
        aiIsBurstBest = r.ai_is_burst_best != 0
        parentPhotoID = r.parent_photo_id
        copyName = cString(r.copy_name)
    }

    /// Thumbnail rendered with this photo's edits, next to the original one
    var editedThumbPath: String? {
        guard isEdited, !thumbPath.isEmpty else { return nil }
        return CatalogBridge.editedThumbURL(photoID: id, thumbDir: URL(fileURLWithPath: thumbPath).deletingLastPathComponent()).path
    }

    /// Camera metadata for an exported file. GPS is written only when it came from the file or was set by hand,
    /// never from an AI guess.
    func exportExif(includeLocation: Bool) -> pc_exif_t {
        var ex = pc_exif_t()
        writeCString(cameraMake, to: &ex.camera_make)
        writeCString(cameraModel, to: &ex.camera_model)
        writeCString(lensModel, to: &ex.lens_model)
        writeCString(dateTaken, to: &ex.date_taken)
        ex.iso = Int32(clamping: iso)
        ex.exposure_time = exposureTime
        ex.aperture = aperture
        ex.focal_length = focalLength
        if includeLocation, hasGPS, geoSource == 1 || geoSource == 3 {
            ex.has_gps = 1
            ex.gps_lat = gpsLat
            ex.gps_lon = gpsLon
        }
        return ex
    }

    var geoSourceBadge: String {
        switch geoSource {
        case 1: return "EXIF GPS"
        case 2: return String(format: "AI guess · %d%%", Int((geoConfidence * 100).rounded()))
        case 3: return "Manual"
        default: return ""
        }
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedShutter: String {
        guard exposureTime > 0 else { return "—" }
        if exposureTime >= 1.0 { return String(format: "%.1fs", exposureTime) }
        return "1/\(max(1, Int((1.0 / exposureTime).rounded())))s"
    }

    var formattedAperture: String {
        aperture > 0 ? String(format: "f/%.1f", aperture) : "—"
    }

    var formattedFocal: String {
        focalLength > 0 ? String(format: "%.0f mm", focalLength) : "—"
    }
}

struct FolderItem: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String
    let count: Int
}

struct AlbumItem: Identifiable, Hashable {
    let id: Int64
    let name: String
    let count: Int
}

struct LocationItem: Identifiable, Hashable {
    var id: String { label }
    let label: String
    let country: String
    let city: String
    let lat: Double
    let lon: Double
    let count: Int
    let aiCount: Int
}

struct TripItem: Identifiable, Hashable {
    var id: String { "\(locationLabel)|\(startDate)|\(endDate)" }
    let title: String
    let locationLabel: String
    let startDate: String
    let endDate: String
    let lat: Double
    let lon: Double
    let count: Int
}

struct AIGroupItem: Identifiable, Hashable {
    var id: String { label }
    let label: String
    let count: Int

    var icon: String {
        switch label {
        case "Portrait": return "person.crop.rectangle"
        case "People": return "person.2"
        case "Snow & Winter": return "snowflake"
        case "Landscape": return "mountain.2"
        case "Night": return "moon.stars"
        case "Architecture": return "building.2"
        case "Animals": return "pawprint"
        case "Food": return "fork.knife"
        case "Close-Up": return "camera.macro"
        default: return "sparkles"
        }
    }
}

struct AISummary: Equatable, Sendable {
    var analyzed = 0
    var best = 0
    var blurry = 0
    var blinked = 0
    var duplicates = 0
    var burstGroups = 0
}

struct GeoPrediction {
    let lat: Double
    let lon: Double
    let confidence: Float
    let spreadKm: Float
    let topkCoords: [(Double, Double)]
    let topkProbs: [Float]
}

struct GeoProtoMatch: Sendable {
    let found: Bool
    let similarity: Float
    let lat: Double
    let lon: Double
    let country: String
    let city: String
    let label: String
}

struct PresetItem: Identifiable {
    let id: Int64
    let name: String
    let category: String
    let tags: String
    let description: String
    let isBuiltin: Bool
    var isFavorite: Bool
    var params: pc_edit_params_t

    init(record r: pc_preset_record_t) {
        id = r.id
        name = cString(r.name)
        category = cString(r.category)
        tags = cString(r.tags)
        description = cString(r.description)
        isBuiltin = r.is_builtin != 0
        isFavorite = r.is_favorite != 0
        params = r.params
    }
}

struct SnapshotItem: Identifiable {
    let id: Int64
    let photoID: Int64
    let name: String
    let params: pc_edit_params_t
    let createdAt: Int64

    init(record r: pc_snapshot_record_t) {
        id = r.id
        photoID = r.photo_id
        name = cString(r.name)
        params = r.params
        createdAt = r.created_at
    }
}

struct PaletteSwatch: Identifiable, Hashable {
    let id: Int
    let r: Float
    let g: Float
    let b: Float

    var hexString: String {
        let ri = max(0, min(255, Int((r * 255).rounded())))
        let gi = max(0, min(255, Int((g * 255).rounded())))
        let bi = max(0, min(255, Int((b * 255).rounded())))
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    var color: Color {
        Color(red: Double(r), green: Double(g), blue: Double(b))
    }
}

struct HistogramData {
    var r: [UInt32] = Array(repeating: 0, count: 256)
    var g: [UInt32] = Array(repeating: 0, count: 256)
    var b: [UInt32] = Array(repeating: 0, count: 256)
    var luma: [UInt32] = Array(repeating: 0, count: 256)
    var maxCount: UInt32 = 1
    var shadowClipPct: Float = 0
    var highlightClipPct: Float = 0

    init() {}

    init(raw h: pc_histogram_t) {
        r = withUnsafeBytes(of: h.r) { Array($0.bindMemory(to: UInt32.self)) }
        g = withUnsafeBytes(of: h.g) { Array($0.bindMemory(to: UInt32.self)) }
        b = withUnsafeBytes(of: h.b) { Array($0.bindMemory(to: UInt32.self)) }
        luma = withUnsafeBytes(of: h.luma) { Array($0.bindMemory(to: UInt32.self)) }
        maxCount = max(1, h.max_count)
        shadowClipPct = h.shadow_clip_pct
        highlightClipPct = h.highlight_clip_pct
    }
}

struct VectorscopeData: Sendable {
    var grid: [UInt32] = Array(repeating: 0, count: 64 * 64)
    var maxCount: UInt32 = 1

    init() {}

    init(grid: [UInt32], maxCount: UInt32) {
        self.grid = grid
        self.maxCount = max(1, maxCount)
    }
}

struct SceneAnalysis {
    let meanLuma: Float
    let dynamicRange: Float
    let warmth: Float
    let saturation: Float
    let skyRatio: Float
    let foliageRatio: Float
    let skinRatio: Float
    let isLowKey: Bool
    let isHighKey: Bool
    let isLandscapeLike: Bool
    let isPortraitLike: Bool
    let summary: String
    let raw: pc_scene_analysis_t

    init(raw s: pc_scene_analysis_t) {
        self.raw = s
        meanLuma = s.mean_luma
        dynamicRange = s.dynamic_range
        warmth = s.warmth
        saturation = s.saturation
        skyRatio = s.sky_ratio
        foliageRatio = s.foliage_ratio
        skinRatio = s.skin_ratio
        isLowKey = s.is_low_key != 0
        isHighKey = s.is_high_key != 0
        isLandscapeLike = s.is_landscape_like != 0
        isPortraitLike = s.is_portrait_like != 0
        summary = cString(s.summary)
    }

    var pills: [String] {
        summary.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

enum FilmstripFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case picks = "Picks"
    case rated = "3★+"
    case unflagged = "New"
    var id: String { rawValue }
}

enum SyncTarget: String, CaseIterable, Identifiable, Sendable {
    case selected = "Selected"
    case picks = "All Picks"
    case currentView = "Current View"
    var id: String { rawValue }
}

enum ExportScope: String, CaseIterable, Identifiable, Sendable {
    case active = "Active Photo"
    case selected = "Selected"
    case picks = "All Picks"
    var id: String { rawValue }
}

struct TriageToast: Equatable, Sendable {
    let id = UUID()
    let icon: String
    let text: String
    let colorName: String
}

struct EditSyncMask: Equatable, Sendable {
    var whiteBalance: Bool = true
    var exposureAndTone: Bool = true
    var presenceAndDetail: Bool = true
    var colorAndHSL: Bool = true
    var creativeAndMood: Bool = true
    var portrait: Bool = true
    var cropAndTransform: Bool = false
    var dodgeAndBurn: Bool = false

    static let defaultPaste = EditSyncMask()
    static let all = EditSyncMask(
        whiteBalance: true, exposureAndTone: true, presenceAndDetail: true,
        colorAndHSL: true, creativeAndMood: true, portrait: true,
        cropAndTransform: true, dodgeAndBurn: true
    )
    static let none = EditSyncMask(
        whiteBalance: false, exposureAndTone: false, presenceAndDetail: false,
        colorAndHSL: false, creativeAndMood: false, portrait: false,
        cropAndTransform: false, dodgeAndBurn: false
    )

    var anySelected: Bool {
        whiteBalance || exposureAndTone || presenceAndDetail || colorAndHSL ||
        creativeAndMood || portrait || cropAndTransform || dodgeAndBurn
    }
}

struct ExportPreset: Identifiable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let icon: String
    let format: Int32
    let quality: Double
    let bitDepth: Int32
    let resizeMode: Int32
    let resizeValue: Int
    let colorSpace: Int32
    let suffix: String

    static let builtIns: [ExportPreset] = [
        ExportPreset(
            id: "ig", name: "Instagram", subtitle: "JPEG 88% · 2048px · sRGB", icon: "camera",
            format: Int32(PC_EXPORT_JPEG), quality: 88, bitDepth: 8,
            resizeMode: Int32(PC_RESIZE_LONG_EDGE), resizeValue: 2048,
            colorSpace: Int32(PC_CS_SRGB), suffix: "_ig"
        ),
        ExportPreset(
            id: "web", name: "Web", subtitle: "WebP 85% · 2560px · sRGB", icon: "globe",
            format: Int32(PC_EXPORT_WEBP), quality: 85, bitDepth: 8,
            resizeMode: Int32(PC_RESIZE_LONG_EDGE), resizeValue: 2560,
            colorSpace: Int32(PC_CS_SRGB), suffix: "_web"
        ),
        ExportPreset(
            id: "client", name: "Client Full", subtitle: "JPEG 95% · Full · P3", icon: "person.2",
            format: Int32(PC_EXPORT_JPEG), quality: 95, bitDepth: 8,
            resizeMode: Int32(PC_RESIZE_NONE), resizeValue: 2048,
            colorSpace: Int32(PC_CS_DISPLAY_P3), suffix: "_edit"
        ),
        ExportPreset(
            id: "print", name: "Print 16-bit", subtitle: "TIFF 16-bit · Full · Adobe", icon: "printer",
            format: Int32(PC_EXPORT_TIFF), quality: 100, bitDepth: 16,
            resizeMode: Int32(PC_RESIZE_NONE), resizeValue: 2048,
            colorSpace: Int32(PC_CS_ADOBE_RGB), suffix: "_print"
        )
    ]
}

struct ExportSettings {
    var format: Int32 = Int32(PC_EXPORT_JPEG)
    var quality: Double = 92
    var bitDepth: Int32 = 8
    var resizeMode: Int32 = Int32(PC_RESIZE_NONE)
    var resizeValue: Int = 2048
    var colorSpace: Int32 = Int32(PC_CS_SRGB)
    var suffix: String = "_photocat"
    var destinationFolder: URL? = nil
    var openInFinder: Bool = true
    var includeMetadata: Bool = true
    /// Off by default: a shared photo should not reveal where it was taken unless asked to
    var includeLocation: Bool = false
    var superResScale: Int = 1

    /// First free name in `folder`: never the original, an existing file, or a file from the same batch
    static func uniqueURL(in folder: URL, base: String, suffix: String, ext: String) -> URL {
        var url = folder.appendingPathComponent("\(base)\(suffix).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base)\(suffix)-\(n).\(ext)")
            n += 1
        }
        return url
    }

    /// How many photos to export at once. A full-size photo with heavy edits needs about 125 bytes per pixel
    /// (7 GB at 61 MP), and swapping is far slower than waiting. Each photo already uses every core.
    static func concurrency(largestPixelCount: Int,
                            memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        let perPhoto = Double(max(largestPixelCount, 12_000_000)) * 125
        return max(1, min(4, Int(Double(memory) * 0.6 / perPhoto)))
    }

    mutating func apply(_ preset: ExportPreset) {
        format = preset.format
        quality = preset.quality
        bitDepth = preset.bitDepth
        resizeMode = preset.resizeMode
        resizeValue = preset.resizeValue
        colorSpace = preset.colorSpace
        suffix = preset.suffix
    }

    var fileExtension: String {
        switch format {
        case Int32(PC_EXPORT_PNG): return "png"
        case Int32(PC_EXPORT_TIFF): return "tif"
        case Int32(PC_EXPORT_WEBP): return "webp"
        case Int32(PC_EXPORT_HEIC_HDR): return "heic"
        default: return "jpg"
        }
    }

    var rawOptions: pc_export_options_t {
        pc_export_options_t(
            format: format,
            quality: Int32(quality),
            bit_depth: bitDepth,
            resize_mode: resizeMode,
            resize_value: Int32(resizeValue),
            color_space: colorSpace
        )
    }
}

// MARK: - Edit Params Helpers

extension pc_edit_params_t {
    static func makeDefault() -> pc_edit_params_t {
        var p = pc_edit_params_t()
        pc_edit_params_default(&p)
        return p
    }

    var isIdentity: Bool {
        var copy = self
        return pc_edit_params_is_identity(&copy) != 0
    }

    func isToolEnabled(_ flag: UInt32) -> Bool {
        (enabled_tools & flag) != 0
    }

    mutating func toggleTool(_ flag: UInt32) {
        enabled_tools ^= flag
    }

    mutating func resetTool(_ flag: UInt32) {
        let d = pc_edit_params_t.makeDefault()
        enabled_tools |= flag
        switch flag {
        case UInt32(PC_TOOL_DEVELOP):
            exposure = d.exposure; contrast = d.contrast; highlights = d.highlights
            shadows = d.shadows; whites = d.whites; blacks = d.blacks
            temperature = d.temperature; tint = d.tint
            curve_rgb = d.curve_rgb; curve_r = d.curve_r; curve_g = d.curve_g; curve_b = d.curve_b
            dev_sharpen = 0; dev_sharpen_radius = d.dev_sharpen_radius; dev_sharpen_masking = 0
            dev_denoise_luma = 0; dev_denoise_color = 0; dev_denoise_boost = 0
            optics_distortion = 0; optics_devignette = 0; optics_vignette_midpoint = d.optics_vignette_midpoint; optics_ca = 0
            transform_vertical = 0; transform_horizontal = 0; transform_aspect = 0
            hdr_fusion = 0
        case UInt32(PC_TOOL_ENHANCE):
            accent = d.accent; sky_enhancer = d.sky_enhancer
        case UInt32(PC_TOOL_CROP):
            crop_x = d.crop_x; crop_y = d.crop_y; crop_w = d.crop_w; crop_h = d.crop_h
            straighten = d.straighten; rotate_steps = d.rotate_steps; flip_h = d.flip_h; flip_v = d.flip_v
        case UInt32(PC_TOOL_STRUCTURE):
            structure_amount = d.structure_amount; structure_boost = d.structure_boost
        case UInt32(PC_TOOL_COLOR):
            saturation = d.saturation; vibrance = d.vibrance; remove_color_cast = d.remove_color_cast
            hsl_hue = d.hsl_hue; hsl_sat = d.hsl_sat; hsl_lum = d.hsl_lum
        case UInt32(PC_TOOL_BW):
            bw_enabled = 0; bw_lum = d.bw_lum; bw_sat = d.bw_sat
        case UInt32(PC_TOOL_DETAILS):
            details_small = d.details_small; details_medium = d.details_medium
            details_large = d.details_large; details_masking = 0
            sharpen_amount = d.sharpen_amount; sharpen_radius = d.sharpen_radius; sharpen_masking = 0
        case UInt32(PC_TOOL_DENOISE):
            denoise_luma = d.denoise_luma; denoise_color = d.denoise_color; denoise_boost = 0
        case UInt32(PC_TOOL_VIGNETTE):
            vignette_amount = d.vignette_amount; vignette_size = d.vignette_size
            vignette_roundness = d.vignette_roundness; vignette_feather = d.vignette_feather
            vignette_inner_light = d.vignette_inner_light
            vignette_center_x = d.vignette_center_x; vignette_center_y = d.vignette_center_y
        case UInt32(PC_TOOL_RELIGHT):
            relight_near = d.relight_near; relight_far = d.relight_far; relight_depth = d.relight_depth
            relight_dehalo = d.relight_dehalo; relight_warmth_near = d.relight_warmth_near; relight_warmth_far = d.relight_warmth_far
        case UInt32(PC_TOOL_ATMOSPHERE):
            atmosphere_amount = d.atmosphere_amount; atmosphere_depth = d.atmosphere_depth
            atmosphere_lightness = d.atmosphere_lightness; atmosphere_mode = d.atmosphere_mode
        case UInt32(PC_TOOL_LANDSCAPE):
            golden_hour = 0; dehaze = 0; foliage_enhancer = 0; foliage_hue = 0
        case UInt32(PC_TOOL_SUNRAYS):
            sun_amount = 0; sun_look = d.sun_look; sun_length = d.sun_length; sun_penetration = d.sun_penetration
            sun_radius = d.sun_radius; sun_glow_radius = d.sun_glow_radius; sun_glow_amount = d.sun_glow_amount
            sun_rays_number = d.sun_rays_number; sun_randomize = 0; sun_warmth = d.sun_warmth; sun_rays_warmth = d.sun_rays_warmth
            sun_center_x = d.sun_center_x; sun_center_y = d.sun_center_y
        case UInt32(PC_TOOL_DRAMATIC):
            dramatic_amount = d.dramatic_amount; dramatic_local_contrast = d.dramatic_local_contrast
            dramatic_brightness = d.dramatic_brightness; dramatic_saturation = d.dramatic_saturation
        case UInt32(PC_TOOL_GLOW):
            glow_type = d.glow_type; glow_amount = 0; glow_softness = d.glow_softness
            glow_brightness = 0; glow_contrast = 0; glow_warmth = 0
        case UInt32(PC_TOOL_MATTE):
            matte_amount = 0; matte_fade = d.matte_fade; matte_contrast = 0
            matte_vividness = d.matte_vividness; matte_tone_range = d.matte_tone_range
            matte_tone_hue = 0; matte_tone_sat = 0
        case UInt32(PC_TOOL_HIGH_KEY):
            highkey_amount = 0; highkey_standard = d.highkey_standard; highkey_dynamic = 0
            highkey_blacks = 0; highkey_glow = 0; highkey_saturation = 0; highkey_contrast = 0
        case UInt32(PC_TOOL_MOOD):
            lut_builtin_id = 0; lut_path = d.lut_path; lut_amount = 0
            lut_contrast = 0; lut_saturation = 0
        case UInt32(PC_TOOL_TONING):
            toning_amount = d.toning_amount; toning_highlights_hue = 0; toning_highlights_sat = 0
            toning_shadows_hue = 0; toning_shadows_sat = 0; toning_balance = 0
        case UInt32(PC_TOOL_GRAIN):
            grain_amount = 0; grain_size = d.grain_size; grain_roughness = d.grain_roughness
        case UInt32(PC_TOOL_SUPERCONTRAST):
            sc_highlights = 0; sc_highlights_balance = 0
            sc_midtones = 0; sc_midtones_balance = 0
            sc_shadows = 0; sc_shadows_balance = 0
        case UInt32(PC_TOOL_COLOR_HARMONY):
            ch_brilliance = 0; ch_warmth = 0; ch_contrast_amount = 0; ch_contrast_hue = 0
            ch_split_warm = 0; ch_split_cool = 0
            ch_bal_sh = (0, 0, 0); ch_bal_mid = (0, 0, 0); ch_bal_hi = (0, 0, 0)
        case UInt32(PC_TOOL_DODGE_BURN):
            dodge_burn_amount = d.dodge_burn_amount; dodge_burn_count = 0
        case UInt32(PC_TOOL_AI_RETOUCH):
            rsfnet_style = Int32(PC_RSFNET_NONE); rsfnet_amount = 100; ai_sliders_applied = 0
            ai_base = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        case UInt32(PC_TOOL_PORTRAIT):
            portrait_blemish_amount = d.portrait_blemish_amount
            heal_spot_count = 0
            portrait_skin_smooth = 0
            portrait_eye_enhance = 0
            portrait_undereye = 0
            portrait_face_light = 0
        case UInt32(PC_TOOL_CALIBRATION):
            cal_shadow_tint = 0; cal_red_hue = 0; cal_red_sat = 0
            cal_green_hue = 0; cal_green_sat = 0; cal_blue_hue = 0; cal_blue_sat = 0
        case UInt32(PC_TOOL_POINT_COLOR):
            point_colors = d.point_colors
        case UInt32(PC_TOOL_MASKS):
            mask_count = 0; masks = d.masks
        case UInt32(PC_TOOL_LENS_BLUR):
            lens_blur_amount = 0; lens_blur_focus_x = 0.5; lens_blur_focus_y = 0.5
            lens_blur_focus_depth = -1; lens_blur_focus_range = 25; lens_blur_bokeh_boost = 30
        case UInt32(PC_TOOL_ERASE):
            erase_stroke_count = 0
        case UInt32(PC_TOOL_AI_DENOISE):
            ai_denoise_amount = 0
        default:
            break
        }
    }

    func isToolModified(_ flag: UInt32) -> Bool {
        func nz(_ v: Float) -> Bool { abs(v) > 0.01 }
        switch flag {
        case UInt32(PC_TOOL_DEVELOP):
            let curvesMoved =
                abs(curve_rgb.0 - 0) > 0.005 || abs(curve_rgb.1 - 0.25) > 0.005 || abs(curve_rgb.2 - 0.5) > 0.005 || abs(curve_rgb.3 - 0.75) > 0.005 || abs(curve_rgb.4 - 1.0) > 0.005 ||
                abs(curve_r.0 - 0) > 0.005 || abs(curve_r.1 - 0.25) > 0.005 || abs(curve_r.2 - 0.5) > 0.005 || abs(curve_r.3 - 0.75) > 0.005 || abs(curve_r.4 - 1.0) > 0.005 ||
                abs(curve_g.0 - 0) > 0.005 || abs(curve_g.1 - 0.25) > 0.005 || abs(curve_g.2 - 0.5) > 0.005 || abs(curve_g.3 - 0.75) > 0.005 || abs(curve_g.4 - 1.0) > 0.005 ||
                abs(curve_b.0 - 0) > 0.005 || abs(curve_b.1 - 0.25) > 0.005 || abs(curve_b.2 - 0.5) > 0.005 || abs(curve_b.3 - 0.75) > 0.005 || abs(curve_b.4 - 1.0) > 0.005
            return nz(exposure) || nz(contrast) || nz(highlights) || nz(shadows) || nz(whites) || nz(blacks) || nz(temperature) || nz(tint) || curvesMoved ||
                nz(dev_sharpen) || nz(dev_denoise_luma) || nz(dev_denoise_color) ||
                nz(optics_distortion) || nz(optics_devignette) || nz(optics_ca) ||
                nz(transform_vertical) || nz(transform_horizontal) || nz(transform_aspect) ||
                nz(hdr_fusion)
        case UInt32(PC_TOOL_ENHANCE):
            return nz(accent) || nz(sky_enhancer)
        case UInt32(PC_TOOL_CROP):
            return nz(crop_x) || nz(crop_y) || abs(crop_w - 1) > 0.005 || abs(crop_h - 1) > 0.005 || nz(straighten) || rotate_steps != 0 || flip_h != 0 || flip_v != 0
        case UInt32(PC_TOOL_STRUCTURE):
            return nz(structure_amount) || nz(structure_boost)
        case UInt32(PC_TOOL_COLOR):
            let hslMoved = [hsl_hue.0, hsl_hue.1, hsl_hue.2, hsl_hue.3, hsl_hue.4, hsl_hue.5, hsl_hue.6, hsl_hue.7,
                            hsl_sat.0, hsl_sat.1, hsl_sat.2, hsl_sat.3, hsl_sat.4, hsl_sat.5, hsl_sat.6, hsl_sat.7,
                            hsl_lum.0, hsl_lum.1, hsl_lum.2, hsl_lum.3, hsl_lum.4, hsl_lum.5, hsl_lum.6, hsl_lum.7].contains { nz($0) }
            return nz(saturation) || nz(vibrance) || nz(remove_color_cast) || hslMoved
        case UInt32(PC_TOOL_BW):
            return bw_enabled != 0
        case UInt32(PC_TOOL_DETAILS):
            return nz(details_small) || nz(details_medium) || nz(details_large) || nz(sharpen_amount)
        case UInt32(PC_TOOL_DENOISE):
            return nz(denoise_luma) || nz(denoise_color)
        case UInt32(PC_TOOL_VIGNETTE):
            return nz(vignette_amount) || nz(vignette_inner_light)
        case UInt32(PC_TOOL_RELIGHT):
            return nz(relight_near) || nz(relight_far) || nz(relight_warmth_near) || nz(relight_warmth_far)
        case UInt32(PC_TOOL_ATMOSPHERE):
            return nz(atmosphere_amount)
        case UInt32(PC_TOOL_LANDSCAPE):
            return nz(golden_hour) || nz(dehaze) || nz(foliage_enhancer) || nz(foliage_hue)
        case UInt32(PC_TOOL_SUNRAYS):
            return nz(sun_amount)
        case UInt32(PC_TOOL_DRAMATIC):
            return nz(dramatic_amount)
        case UInt32(PC_TOOL_GLOW):
            return nz(glow_amount)
        case UInt32(PC_TOOL_MATTE):
            return nz(matte_amount)
        case UInt32(PC_TOOL_HIGH_KEY):
            return nz(highkey_amount)
        case UInt32(PC_TOOL_MOOD):
            return nz(lut_amount) && (lut_builtin_id > 0 || !cString(lut_path).isEmpty)
        case UInt32(PC_TOOL_TONING):
            return nz(toning_amount) && (nz(toning_highlights_sat) || nz(toning_shadows_sat))
        case UInt32(PC_TOOL_GRAIN):
            return nz(grain_amount)
        case UInt32(PC_TOOL_SUPERCONTRAST):
            return nz(sc_highlights) || nz(sc_midtones) || nz(sc_shadows)
        case UInt32(PC_TOOL_COLOR_HARMONY):
            return nz(ch_brilliance) || nz(ch_warmth) || nz(ch_contrast_amount) || nz(ch_split_warm) || nz(ch_split_cool) ||
                nz(ch_bal_sh.0) || nz(ch_bal_sh.1) || nz(ch_bal_sh.2) ||
                nz(ch_bal_mid.0) || nz(ch_bal_mid.1) || nz(ch_bal_mid.2) ||
                nz(ch_bal_hi.0) || nz(ch_bal_hi.1) || nz(ch_bal_hi.2)
        case UInt32(PC_TOOL_DODGE_BURN):
            return dodge_burn_count > 0 && nz(dodge_burn_amount)
        case UInt32(PC_TOOL_AI_RETOUCH):
            return rsfnet_style > 0 && nz(rsfnet_amount)
        case UInt32(PC_TOOL_PORTRAIT):
            return (heal_spot_count > 0 && nz(portrait_blemish_amount)) ||
                nz(portrait_skin_smooth) || nz(portrait_eye_enhance) ||
                nz(portrait_undereye) || nz(portrait_face_light)
        case UInt32(PC_TOOL_CALIBRATION):
            return nz(cal_shadow_tint) || nz(cal_red_hue) || nz(cal_red_sat) ||
                nz(cal_green_hue) || nz(cal_green_sat) || nz(cal_blue_hue) || nz(cal_blue_sat)
        case UInt32(PC_TOOL_POINT_COLOR):
            return withUnsafeBytes(of: point_colors) { raw in
                let buf = raw.bindMemory(to: pc_point_color_t.self)
                return buf.contains { $0.enabled != 0 && (nz($0.shift_h) || nz($0.shift_s) || nz($0.shift_l)) }
            }
        case UInt32(PC_TOOL_MASKS):
            return mask_count > 0
        case UInt32(PC_TOOL_LENS_BLUR):
            return nz(lens_blur_amount)
        case UInt32(PC_TOOL_ERASE):
            return erase_stroke_count > 0
        case UInt32(PC_TOOL_AI_DENOISE):
            return nz(ai_denoise_amount)
        default:
            return false
        }
    }

    func blended(with target: pc_edit_params_t, amount: Float) -> pc_edit_params_t {
        let outPtr = UnsafeMutablePointer<pc_edit_params_t>.allocate(capacity: 1)
        defer { outPtr.deallocate() }
        withUnsafePointer(to: self) { bPtr in
            withUnsafePointer(to: target) { tPtr in
                pc_edit_params_blend(bPtr, tPtr, amount, outPtr)
            }
        }
        return outPtr.move()
    }

    /// Default look with this photo's own crop, rotation and flips
    var neutralPreservingGeometry: pc_edit_params_t {
        let outPtr = UnsafeMutablePointer<pc_edit_params_t>.allocate(capacity: 1)
        defer { outPtr.deallocate() }
        pc_edit_params_default(outPtr)
        outPtr.pointee.crop_x = crop_x
        outPtr.pointee.crop_y = crop_y
        outPtr.pointee.crop_w = crop_w
        outPtr.pointee.crop_h = crop_h
        outPtr.pointee.straighten = straighten
        outPtr.pointee.rotate_steps = rotate_steps
        outPtr.pointee.flip_h = flip_h
        outPtr.pointee.flip_v = flip_v
        let crop = UInt32(PC_TOOL_CROP)
        outPtr.pointee.enabled_tools = (outPtr.pointee.enabled_tools & ~crop) | (enabled_tools & crop)
        return outPtr.move()
    }

    var jsonString: String? {
        var p = self
        var out: UnsafeMutablePointer<CChar>?
        guard pc_edit_params_to_json(&p, &out) == PC_OK, let s = out else { return nil }
        defer { pc_free_string(s) }
        return String(cString: s)
    }

    init?(json: String) {
        var p = pc_edit_params_t.makeDefault()
        guard json.withCString({ pc_edit_params_from_json($0, &p) }) == PC_OK else { return nil }
        self = p
    }

    /// `photoSize`: the uncropped photo these edits belong to; its proportions keep local edits in place when the crop changes
    func applying(from src: pc_edit_params_t, mask: EditSyncMask, photoSize: PhotoSize = PhotoSize(3, 2)) -> pc_edit_params_t {
        var out = self
        func syncToolBit(_ flag: UInt32) {
            if (src.enabled_tools & flag) != 0 {
                out.enabled_tools |= flag
            } else {
                out.enabled_tools &= ~flag
            }
        }

        if mask.whiteBalance {
            out.temperature = src.temperature
            out.tint = src.tint
            if (src.enabled_tools & UInt32(PC_TOOL_DEVELOP)) != 0 {
                out.enabled_tools |= UInt32(PC_TOOL_DEVELOP)
            }
        }
        if mask.exposureAndTone {
            out.exposure = src.exposure
            out.contrast = src.contrast
            out.highlights = src.highlights
            out.shadows = src.shadows
            out.whites = src.whites
            out.blacks = src.blacks
            out.curve_rgb = src.curve_rgb
            out.curve_r = src.curve_r
            out.curve_g = src.curve_g
            out.curve_b = src.curve_b
            out.accent = src.accent
            out.sky_enhancer = src.sky_enhancer
            syncToolBit(UInt32(PC_TOOL_DEVELOP))
            syncToolBit(UInt32(PC_TOOL_ENHANCE))
        }
        if mask.presenceAndDetail {
            out.structure_amount = src.structure_amount
            out.structure_boost = src.structure_boost
            out.dev_sharpen = src.dev_sharpen
            out.dev_sharpen_radius = src.dev_sharpen_radius
            out.dev_sharpen_masking = src.dev_sharpen_masking
            out.dev_denoise_luma = src.dev_denoise_luma
            out.dev_denoise_color = src.dev_denoise_color
            out.dev_denoise_boost = src.dev_denoise_boost
            out.optics_distortion = src.optics_distortion
            out.optics_devignette = src.optics_devignette
            out.optics_vignette_midpoint = src.optics_vignette_midpoint
            out.optics_ca = src.optics_ca
            out.details_small = src.details_small
            out.details_medium = src.details_medium
            out.details_large = src.details_large
            out.details_masking = src.details_masking
            out.sharpen_amount = src.sharpen_amount
            out.sharpen_radius = src.sharpen_radius
            out.sharpen_masking = src.sharpen_masking
            out.denoise_luma = src.denoise_luma
            out.denoise_color = src.denoise_color
            out.denoise_boost = src.denoise_boost
            out.golden_hour = src.golden_hour
            out.dehaze = src.dehaze
            out.foliage_enhancer = src.foliage_enhancer
            out.foliage_hue = src.foliage_hue
            out.sc_highlights = src.sc_highlights
            out.sc_highlights_balance = src.sc_highlights_balance
            out.sc_midtones = src.sc_midtones
            out.sc_midtones_balance = src.sc_midtones_balance
            out.sc_shadows = src.sc_shadows
            out.sc_shadows_balance = src.sc_shadows_balance
            syncToolBit(UInt32(PC_TOOL_STRUCTURE))
            syncToolBit(UInt32(PC_TOOL_DETAILS))
            syncToolBit(UInt32(PC_TOOL_DENOISE))
            syncToolBit(UInt32(PC_TOOL_LANDSCAPE))
            syncToolBit(UInt32(PC_TOOL_SUPERCONTRAST))
        }
        if mask.colorAndHSL {
            out.saturation = src.saturation
            out.vibrance = src.vibrance
            out.remove_color_cast = src.remove_color_cast
            out.hsl_hue = src.hsl_hue
            out.hsl_sat = src.hsl_sat
            out.hsl_lum = src.hsl_lum
            out.bw_enabled = src.bw_enabled
            out.bw_lum = src.bw_lum
            out.bw_sat = src.bw_sat
            out.toning_amount = src.toning_amount
            out.toning_highlights_hue = src.toning_highlights_hue
            out.toning_highlights_sat = src.toning_highlights_sat
            out.toning_shadows_hue = src.toning_shadows_hue
            out.toning_shadows_sat = src.toning_shadows_sat
            out.toning_balance = src.toning_balance
            out.ch_brilliance = src.ch_brilliance
            out.ch_warmth = src.ch_warmth
            out.ch_contrast_amount = src.ch_contrast_amount
            out.ch_contrast_hue = src.ch_contrast_hue
            out.ch_split_warm = src.ch_split_warm
            out.ch_split_cool = src.ch_split_cool
            out.ch_bal_sh = src.ch_bal_sh
            out.ch_bal_mid = src.ch_bal_mid
            out.ch_bal_hi = src.ch_bal_hi
            out.cal_shadow_tint = src.cal_shadow_tint
            out.cal_red_hue = src.cal_red_hue
            out.cal_red_sat = src.cal_red_sat
            out.cal_green_hue = src.cal_green_hue
            out.cal_green_sat = src.cal_green_sat
            out.cal_blue_hue = src.cal_blue_hue
            out.cal_blue_sat = src.cal_blue_sat
            out.point_colors = src.point_colors
            syncToolBit(UInt32(PC_TOOL_COLOR))
            syncToolBit(UInt32(PC_TOOL_BW))
            syncToolBit(UInt32(PC_TOOL_TONING))
            syncToolBit(UInt32(PC_TOOL_COLOR_HARMONY))
            syncToolBit(UInt32(PC_TOOL_CALIBRATION))
            syncToolBit(UInt32(PC_TOOL_POINT_COLOR))
        }
        if mask.creativeAndMood {
            out.lut_builtin_id = src.lut_builtin_id
            out.lut_path = src.lut_path
            out.lut_amount = src.lut_amount
            out.lut_contrast = src.lut_contrast
            out.lut_saturation = src.lut_saturation
            out.matte_amount = src.matte_amount
            out.matte_fade = src.matte_fade
            out.matte_contrast = src.matte_contrast
            out.matte_vividness = src.matte_vividness
            out.matte_tone_range = src.matte_tone_range
            out.matte_tone_hue = src.matte_tone_hue
            out.matte_tone_sat = src.matte_tone_sat
            out.glow_type = src.glow_type
            out.glow_amount = src.glow_amount
            out.glow_softness = src.glow_softness
            out.glow_brightness = src.glow_brightness
            out.glow_contrast = src.glow_contrast
            out.glow_warmth = src.glow_warmth
            out.grain_amount = src.grain_amount
            out.grain_size = src.grain_size
            out.grain_roughness = src.grain_roughness
            out.dramatic_amount = src.dramatic_amount
            out.dramatic_local_contrast = src.dramatic_local_contrast
            out.dramatic_brightness = src.dramatic_brightness
            out.dramatic_saturation = src.dramatic_saturation
            out.vignette_amount = src.vignette_amount
            out.vignette_size = src.vignette_size
            out.vignette_roundness = src.vignette_roundness
            out.vignette_feather = src.vignette_feather
            out.vignette_inner_light = src.vignette_inner_light
            out.vignette_center_x = src.vignette_center_x
            out.vignette_center_y = src.vignette_center_y
            out.sun_amount = src.sun_amount
            out.sun_look = src.sun_look
            out.sun_length = src.sun_length
            out.sun_penetration = src.sun_penetration
            out.sun_radius = src.sun_radius
            out.sun_glow_radius = src.sun_glow_radius
            out.sun_glow_amount = src.sun_glow_amount
            out.sun_rays_number = src.sun_rays_number
            out.sun_randomize = src.sun_randomize
            out.sun_warmth = src.sun_warmth
            out.sun_rays_warmth = src.sun_rays_warmth
            out.sun_center_x = src.sun_center_x
            out.sun_center_y = src.sun_center_y
            out.atmosphere_amount = src.atmosphere_amount
            out.atmosphere_depth = src.atmosphere_depth
            out.atmosphere_lightness = src.atmosphere_lightness
            out.atmosphere_mode = src.atmosphere_mode
            syncToolBit(UInt32(PC_TOOL_MOOD))
            syncToolBit(UInt32(PC_TOOL_MATTE))
            syncToolBit(UInt32(PC_TOOL_GLOW))
            syncToolBit(UInt32(PC_TOOL_GRAIN))
            syncToolBit(UInt32(PC_TOOL_DRAMATIC))
            syncToolBit(UInt32(PC_TOOL_VIGNETTE))
            syncToolBit(UInt32(PC_TOOL_SUNRAYS))
            syncToolBit(UInt32(PC_TOOL_ATMOSPHERE))
        }
        if mask.portrait {
            out.highkey_amount = src.highkey_amount
            out.highkey_standard = src.highkey_standard
            out.highkey_dynamic = src.highkey_dynamic
            out.highkey_blacks = src.highkey_blacks
            out.highkey_glow = src.highkey_glow
            out.highkey_saturation = src.highkey_saturation
            out.highkey_contrast = src.highkey_contrast
            out.relight_near = src.relight_near
            out.relight_far = src.relight_far
            out.relight_depth = src.relight_depth
            out.relight_dehalo = src.relight_dehalo
            out.relight_warmth_near = src.relight_warmth_near
            out.relight_warmth_far = src.relight_warmth_far
            let styleChanged = (src.rsfnet_style != out.rsfnet_style)
            out.rsfnet_style = src.rsfnet_style
            out.rsfnet_amount = src.rsfnet_amount
            if mask.exposureAndTone && mask.whiteBalance && mask.colorAndHSL {
                out.ai_sliders_applied = src.ai_sliders_applied
                out.ai_base = src.ai_base
            } else if styleChanged {
                out.ai_sliders_applied = 0
                out.ai_base = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
            }
            syncToolBit(UInt32(PC_TOOL_HIGH_KEY))
            syncToolBit(UInt32(PC_TOOL_RELIGHT))
            syncToolBit(UInt32(PC_TOOL_AI_RETOUCH))
        }
        if mask.cropAndTransform {
            out.crop_x = src.crop_x
            out.crop_y = src.crop_y
            out.crop_w = src.crop_w
            out.crop_h = src.crop_h
            out.straighten = src.straighten
            out.rotate_steps = src.rotate_steps
            out.flip_h = src.flip_h
            out.flip_v = src.flip_v
            out.transform_vertical = src.transform_vertical
            out.transform_horizontal = src.transform_horizontal
            out.transform_aspect = src.transform_aspect
            syncToolBit(UInt32(PC_TOOL_CROP))
        }
        out.followGeometry(from: self, photoSize: photoSize)
        if mask.dodgeAndBurn {
            out.dodge_burn_amount = src.dodge_burn_amount
            out.dodge_burn_count = src.dodge_burn_count
            out.dodge_burn_strokes = src.dodge_burn_strokes
            syncToolBit(UInt32(PC_TOOL_DODGE_BURN))
        }
        return out
    }

    func modifiedGroups() -> EditSyncMask {
        func nz(_ v: Float) -> Bool { abs(v) > 0.01 }
        let curvesMoved =
            abs(curve_rgb.0 - 0) > 0.005 || abs(curve_rgb.1 - 0.25) > 0.005 || abs(curve_rgb.2 - 0.5) > 0.005 || abs(curve_rgb.3 - 0.75) > 0.005 || abs(curve_rgb.4 - 1.0) > 0.005 ||
            abs(curve_r.0 - 0) > 0.005 || abs(curve_r.1 - 0.25) > 0.005 || abs(curve_r.2 - 0.5) > 0.005 || abs(curve_r.3 - 0.75) > 0.005 || abs(curve_r.4 - 1.0) > 0.005 ||
            abs(curve_g.0 - 0) > 0.005 || abs(curve_g.1 - 0.25) > 0.005 || abs(curve_g.2 - 0.5) > 0.005 || abs(curve_g.3 - 0.75) > 0.005 || abs(curve_g.4 - 1.0) > 0.005 ||
            abs(curve_b.0 - 0) > 0.005 || abs(curve_b.1 - 0.25) > 0.005 || abs(curve_b.2 - 0.5) > 0.005 || abs(curve_b.3 - 0.75) > 0.005 || abs(curve_b.4 - 1.0) > 0.005
        return EditSyncMask(
            whiteBalance: nz(temperature) || nz(tint),
            exposureAndTone: nz(exposure) || nz(contrast) || nz(highlights) || nz(shadows) || nz(whites) || nz(blacks) || curvesMoved || isToolModified(UInt32(PC_TOOL_ENHANCE)),
            presenceAndDetail: isToolModified(UInt32(PC_TOOL_STRUCTURE)) || isToolModified(UInt32(PC_TOOL_DETAILS)) || isToolModified(UInt32(PC_TOOL_DENOISE)) || isToolModified(UInt32(PC_TOOL_LANDSCAPE)) || isToolModified(UInt32(PC_TOOL_SUPERCONTRAST)) || nz(dev_sharpen) || nz(dev_denoise_luma) || nz(dev_denoise_color) || nz(optics_distortion) || nz(optics_devignette) || nz(optics_ca),
            colorAndHSL: isToolModified(UInt32(PC_TOOL_COLOR)) || isToolModified(UInt32(PC_TOOL_BW)) || isToolModified(UInt32(PC_TOOL_TONING)) || isToolModified(UInt32(PC_TOOL_COLOR_HARMONY)) || isToolModified(UInt32(PC_TOOL_CALIBRATION)) || isToolModified(UInt32(PC_TOOL_POINT_COLOR)),
            creativeAndMood: isToolModified(UInt32(PC_TOOL_MOOD)) || isToolModified(UInt32(PC_TOOL_MATTE)) || isToolModified(UInt32(PC_TOOL_GLOW)) || isToolModified(UInt32(PC_TOOL_GRAIN)) || isToolModified(UInt32(PC_TOOL_DRAMATIC)) || isToolModified(UInt32(PC_TOOL_VIGNETTE)) || isToolModified(UInt32(PC_TOOL_SUNRAYS)) || isToolModified(UInt32(PC_TOOL_ATMOSPHERE)),
            portrait: isToolModified(UInt32(PC_TOOL_HIGH_KEY)) || isToolModified(UInt32(PC_TOOL_RELIGHT)) || isToolModified(UInt32(PC_TOOL_AI_RETOUCH)) || isToolModified(UInt32(PC_TOOL_PORTRAIT)),
            cropAndTransform: isToolModified(UInt32(PC_TOOL_CROP)) || nz(transform_vertical) || nz(transform_horizontal) || nz(transform_aspect),
            dodgeAndBurn: isToolModified(UInt32(PC_TOOL_DODGE_BURN))
        )
    }

    func changedGroups(comparedTo prev: pc_edit_params_t) -> EditSyncMask {
        func groupChanged(_ keyPath: WritableKeyPath<EditSyncMask, Bool>) -> Bool {
            var m = EditSyncMask.none
            m[keyPath: keyPath] = true
            var applied = prev.applying(from: self, mask: m)
            var base = prev
            return memcmp(&applied, &base, MemoryLayout<pc_edit_params_t>.size) != 0
        }
        return EditSyncMask(
            whiteBalance: groupChanged(\.whiteBalance),
            exposureAndTone: groupChanged(\.exposureAndTone),
            presenceAndDetail: groupChanged(\.presenceAndDetail),
            colorAndHSL: groupChanged(\.colorAndHSL),
            creativeAndMood: groupChanged(\.creativeAndMood),
            portrait: groupChanged(\.portrait),
            cropAndTransform: false,
            dodgeAndBurn: false
        )
    }

    // MARK: - Local edits stay on the photo

    /// Call after changing crop, rotation or lens settings. `old` is the geometry the local edits were
    /// placed in; nil when they are in coordinates of the whole photo.
    mutating func followGeometry(from old: pc_edit_params_t?, photoSize: PhotoSize) {
        if let old {
            _ = withUnsafePointer(to: old) { pc_edit_params_follow_geometry(&self, $0, photoSize.width, photoSize.height) }
        } else {
            _ = pc_edit_params_follow_geometry(&self, nil, photoSize.width, photoSize.height)
        }
    }

    /// Switches the crop off for display and moves local edits to match
    mutating func uncrop(photoSize: PhotoSize) {
        pc_edit_params_uncrop(&self, photoSize.width, photoSize.height)
    }

    // MARK: - Point Color / Mask / Erase Tuple Helpers

    func pointColor(at index: Int) -> pc_point_color_t {
        let idx = max(0, min(Int(PC_MAX_POINT_COLORS) - 1, index))
        return withUnsafeBytes(of: point_colors) { raw in
            raw.bindMemory(to: pc_point_color_t.self)[idx]
        }
    }

    mutating func setPointColor(_ value: pc_point_color_t, at index: Int) {
        let idx = max(0, min(Int(PC_MAX_POINT_COLORS) - 1, index))
        withUnsafeMutableBytes(of: &point_colors) { raw in
            raw.bindMemory(to: pc_point_color_t.self)[idx] = value
        }
    }

    func maskLayer(at index: Int) -> pc_mask_layer_t {
        let idx = max(0, min(Int(PC_MAX_MASKS) - 1, index))
        return withUnsafeBytes(of: masks) { raw in
            raw.bindMemory(to: pc_mask_layer_t.self)[idx]
        }
    }

    mutating func setMaskLayer(_ layer: pc_mask_layer_t, at index: Int) {
        let idx = max(0, min(Int(PC_MAX_MASKS) - 1, index))
        withUnsafeMutableBytes(of: &masks) { raw in
            raw.bindMemory(to: pc_mask_layer_t.self)[idx] = layer
        }
    }

    @discardableResult
    mutating func addMaskLayer(_ layer: pc_mask_layer_t) -> Int? {
        let count = Int(mask_count)
        guard count >= 0, count < Int(PC_MAX_MASKS) else { return nil }
        setMaskLayer(layer, at: count)
        mask_count = Int32(count + 1)
        enabled_tools |= UInt32(PC_TOOL_MASKS)
        return count
    }

    mutating func removeMaskLayer(at index: Int) {
        let count = Int(mask_count)
        guard index >= 0, index < count else { return }
        withUnsafeMutableBytes(of: &masks) { raw in
            let buf = raw.bindMemory(to: pc_mask_layer_t.self)
            for i in index..<(count - 1) {
                buf[i] = buf[i + 1]
            }
            buf[count - 1] = pc_mask_layer_t()
        }
        mask_count = Int32(count - 1)
    }

    mutating func addMaskStroke(maskIndex: Int, x: Float, y: Float, radius: Float, feather: Float, erase: Bool) {
        guard maskIndex >= 0, maskIndex < Int(mask_count) else { return }
        var layer = maskLayer(at: maskIndex)
        let sc = Int(layer.stroke_count)
        guard sc >= 0, sc < Int(PC_MAX_MASK_STROKES) else { return }
        let stroke = pc_mask_stroke_t(x: x, y: y, radius: radius, feather: feather, erase: erase ? 1 : 0)
        withUnsafeMutableBytes(of: &layer.strokes) { raw in
            raw.bindMemory(to: pc_mask_stroke_t.self)[sc] = stroke
        }
        layer.stroke_count = Int32(sc + 1)
        setMaskLayer(layer, at: maskIndex)
        enabled_tools |= UInt32(PC_TOOL_MASKS)
    }

    mutating func addEraseStroke(x: Float, y: Float, radius: Float) {
        let sc = Int(erase_stroke_count)
        guard sc >= 0, sc < Int(PC_MAX_ERASE_STROKES) else { return }
        let stroke = pc_erase_stroke_t(x: x, y: y, radius: radius)
        withUnsafeMutableBytes(of: &erase_strokes) { raw in
            raw.bindMemory(to: pc_erase_stroke_t.self)[sc] = stroke
        }
        erase_stroke_count = Int32(sc + 1)
        enabled_tools |= UInt32(PC_TOOL_ERASE)
    }

    mutating func undoLastEraseStroke() {
        if erase_stroke_count > 0 {
            erase_stroke_count -= 1
        }
    }

    func eraseStroke(at index: Int) -> pc_erase_stroke_t {
        let idx = max(0, min(Int(PC_MAX_ERASE_STROKES) - 1, index))
        return withUnsafeBytes(of: erase_strokes) { raw in
            raw.bindMemory(to: pc_erase_stroke_t.self)[idx]
        }
    }
}

extension pc_mask_layer_t {
    func maskStroke(at index: Int) -> pc_mask_stroke_t {
        let idx = max(0, min(Int(PC_MAX_MASK_STROKES) - 1, index))
        return withUnsafeBytes(of: strokes) { raw in
            raw.bindMemory(to: pc_mask_stroke_t.self)[idx]
        }
    }
}

// Tuple indexing helpers for curves (5), color balance (3), and HSL/BW (8)
func getTuple3(_ t: (Float, Float, Float), _ i: Int) -> Float {
    switch i {
    case 0: return t.0
    case 1: return t.1
    default: return t.2
    }
}

func setTuple3(_ t: inout (Float, Float, Float), _ i: Int, _ v: Float) {
    switch i {
    case 0: t.0 = v
    case 1: t.1 = v
    default: t.2 = v
    }
}

func getTuple5(_ t: (Float, Float, Float, Float, Float), _ i: Int) -> Float {
    switch i {
    case 0: return t.0
    case 1: return t.1
    case 2: return t.2
    case 3: return t.3
    default: return t.4
    }
}

func setTuple5(_ t: inout (Float, Float, Float, Float, Float), _ i: Int, _ v: Float) {
    switch i {
    case 0: t.0 = v
    case 1: t.1 = v
    case 2: t.2 = v
    case 3: t.3 = v
    default: t.4 = v
    }
}

func getTuple8(_ t: (Float, Float, Float, Float, Float, Float, Float, Float), _ i: Int) -> Float {
    switch i {
    case 0: return t.0
    case 1: return t.1
    case 2: return t.2
    case 3: return t.3
    case 4: return t.4
    case 5: return t.5
    case 6: return t.6
    default: return t.7
    }
}

func setTuple8(_ t: inout (Float, Float, Float, Float, Float, Float, Float, Float), _ i: Int, _ v: Float) {
    switch i {
    case 0: t.0 = v
    case 1: t.1 = v
    case 2: t.2 = v
    case 3: t.3 = v
    case 4: t.4 = v
    case 5: t.5 = v
    case 6: t.6 = v
    default: t.7 = v
    }
}

// MARK: - Thumbnail Memory Cache (60fps stutter-free scrolling)

final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    static let filmstripMaxPixelSize: Int = 320

    final class DecodeToken: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private weak var operation: Operation?

        fileprivate func attach(_ op: Operation) {
            let shouldCancel: Bool
            lock.lock()
            operation = op
            shouldCancel = cancelled
            lock.unlock()
            if shouldCancel {
                op.cancel()
            }
        }

        var isCancelled: Bool {
            lock.lock()
            let val = cancelled
            lock.unlock()
            return val
        }

        func cancel() {
            let op: Operation?
            lock.lock()
            cancelled = true
            op = operation
            lock.unlock()
            op?.cancel()
        }
    }

    private let cache = NSCache<NSString, NSImage>()
    private let filmstripCache = NSCache<NSString, CGImage>()
    private let filmstripDecodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "photocat.filmstrip.decode"
        q.maxConcurrentOperationCount = 4
        q.qualityOfService = .userInitiated
        return q
    }()
    private let filmstripPrefetchQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "photocat.filmstrip.prefetch"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private let stateLock = NSLock()
    private var missingEditedPaths = Set<String>()

    private init() {
        cache.countLimit = 1200
        cache.totalCostLimit = 256 * 1024 * 1024
        filmstripCache.countLimit = 2400
        filmstripCache.totalCostLimit = 128 * 1024 * 1024
    }

    private static func decodeEagerNSImage(atPath path: String) -> NSImage? {
        let url = URL(fileURLWithPath: path)
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldCache: true
            ]
            if let cg = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) {
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        return NSImage(contentsOfFile: path)
    }

    static func decodeDownsampledCGImage(atPath path: String, maxPixelSize: Int = filmstripMaxPixelSize) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            return cg
        }
        let fullOpts: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceShouldCache: true
        ]
        return CGImageSourceCreateImageAtIndex(src, 0, fullOpts as CFDictionary)
    }

    private func isKnownMissingEditedPath(_ path: String) -> Bool {
        stateLock.lock()
        let missing = missingEditedPaths.contains(path)
        stateLock.unlock()
        return missing
    }

    private func markMissingEditedPath(_ path: String) {
        stateLock.lock()
        missingEditedPaths.insert(path)
        stateLock.unlock()
    }

    func invalidateMissingEditedPaths() {
        stateLock.lock()
        missingEditedPaths.removeAll()
        stateLock.unlock()
    }

    private func storeFilmstripCGImage(_ cg: CGImage, forPath path: String) {
        let cost = max(1, cg.width * cg.height * 4)
        filmstripCache.setObject(cg, forKey: path as NSString, cost: cost)
        stateLock.lock()
        missingEditedPaths.remove(path)
        stateLock.unlock()
    }

    func image(forPath path: String) -> NSImage? {
        cache.object(forKey: path as NSString)
    }

    func store(_ image: NSImage, forPath path: String) {
        let cost = max(1, Int(image.size.width * image.size.height) * 4)
        cache.setObject(image, forKey: path as NSString, cost: cost)
        filmstripCache.removeObject(forKey: path as NSString)
        stateLock.lock()
        missingEditedPaths.remove(path)
        stateLock.unlock()
    }

    /// Synchronous memory-only lookup so cards display cached thumbs on frame 0 without flicker
    func cached(for photo: PhotoItem) -> NSImage? {
        for path in [photo.editedThumbPath, photo.thumbPath].compactMap({ $0 }) where !path.isEmpty {
            if let hit = image(forPath: path) { return hit }
        }
        return nil
    }

    /// Synchronous memory-only CGImage lookup for zero-flicker CALayer filmstrip cells.
    func cachedFilmstripCGImage(editedPath: String?, thumbPath: String) -> CGImage? {
        if let ep = editedPath, !ep.isEmpty, !isKnownMissingEditedPath(ep) {
            if let hit = filmstripCache.object(forKey: ep as NSString) {
                return hit
            }
            if let ns = cache.object(forKey: ep as NSString),
               let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                return cg
            }
        }
        guard !thumbPath.isEmpty else { return nil }
        if let hit = filmstripCache.object(forKey: thumbPath as NSString) {
            return hit
        }
        if let ns = cache.object(forKey: thumbPath as NSString),
           let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        return nil
    }

    /// Bounded, cancellable, downsampled CGImage loader for smooth filmstrip scrolling.
    @discardableResult
    func loadFilmstripCGImage(
        editedPath: String?,
        thumbPath: String,
        maxPixelSize: Int = ThumbnailCache.filmstripMaxPixelSize,
        isPrefetch: Bool = false,
        completion: @escaping @Sendable (CGImage?) -> Void
    ) -> DecodeToken? {
        guard (editedPath?.isEmpty == false) || !thumbPath.isEmpty else {
            return nil
        }
        let token = DecodeToken()
        let queue = isPrefetch ? filmstripPrefetchQueue : filmstripDecodeQueue
        let op = BlockOperation()
        op.addExecutionBlock { [weak self, weak op] in
            guard let self, !token.isCancelled, op?.isCancelled != true else { return }

            var resolved: CGImage?
            if let ep = editedPath, !ep.isEmpty, !self.isKnownMissingEditedPath(ep) {
                if let cached = self.filmstripCache.object(forKey: ep as NSString) {
                    resolved = cached
                } else if let decoded = Self.decodeDownsampledCGImage(atPath: ep, maxPixelSize: maxPixelSize) {
                    self.storeFilmstripCGImage(decoded, forPath: ep)
                    resolved = decoded
                } else {
                    self.markMissingEditedPath(ep)
                }
            }

            if resolved == nil, !token.isCancelled, op?.isCancelled != true, !thumbPath.isEmpty {
                if let cached = self.filmstripCache.object(forKey: thumbPath as NSString) {
                    resolved = cached
                } else if let decoded = Self.decodeDownsampledCGImage(atPath: thumbPath, maxPixelSize: maxPixelSize) {
                    self.storeFilmstripCGImage(decoded, forPath: thumbPath)
                    resolved = decoded
                }
            }

            guard !token.isCancelled, op?.isCancelled != true else { return }
            let finalImage = resolved
            DispatchQueue.main.async {
                guard !token.isCancelled else { return }
                completion(finalImage)
            }
        }
        token.attach(op)
        queue.addOperation(op)
        return token
    }

    /// Thumbnail to show for a photo: the edited render if there is one, else the original
    func load(for photo: PhotoItem) async -> NSImage? {
        for path in [photo.editedThumbPath, photo.thumbPath].compactMap({ $0 }) where !path.isEmpty {
            if let hit = image(forPath: path) { return hit }
            if let ns = await Task.detached(priority: .utility, operation: { Self.decodeEagerNSImage(atPath: path) }).value {
                store(ns, forPath: path)
                return ns
            }
        }
        return nil
    }

    func remove(forPath path: String) {
        cache.removeObject(forKey: path as NSString)
        filmstripCache.removeObject(forKey: path as NSString)
        stateLock.lock()
        missingEditedPaths.remove(path)
        stateLock.unlock()
    }

    func clearAll() {
        cache.removeAllObjects()
        filmstripCache.removeAllObjects()
        filmstripPrefetchQueue.cancelAllOperations()
        stateLock.lock()
        missingEditedPaths.removeAll()
        stateLock.unlock()
    }
}

// MARK: - Neural Photo Enhancement Bridge (ONNX Runtime in C11)

enum AIStyle: Int32, CaseIterable, Identifiable {
    case natural = 0
    case vivid = 1
    case cinema = 2
    case portrait = 3
    case film = 4
    case moody = 5

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .natural: return "AI Natural"
        case .vivid: return "AI Vivid"
        case .cinema: return "AI Cinema"
        case .portrait: return "AI Portrait"
        case .film: return "AI Film"
        case .moody: return "AI Moody"
        }
    }

    var shortName: String {
        switch self {
        case .natural: return "Natural"
        case .vivid: return "Vivid"
        case .cinema: return "Cinema"
        case .portrait: return "Portrait"
        case .film: return "Film"
        case .moody: return "Moody"
        }
    }
}

struct AIPrediction {
    let params: pc_edit_params_t
    let chosenStyle: Int32
    let sceneSummary: String
    let sceneProbs: [Float]

    var pills: [String] {
        sceneSummary.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

enum RSFNetStyle: Int32, CaseIterable, Identifiable {
    case ppr10kA = 1
    case ppr10kB = 2
    case ppr10kC = 3
    case fivek = 4
    case seplutPPR10kA = 5
    case seplutFivek = 6
    case adaintPPR10kA = 7
    case adaintFivek = 8

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .ppr10kA: return "RSFNet PPR10K A"
        case .ppr10kB: return "RSFNet PPR10K B"
        case .ppr10kC: return "RSFNet PPR10K C"
        case .fivek: return "RSFNet FiveK"
        case .seplutPPR10kA: return "SepLUT PPR10K A"
        case .seplutFivek: return "SepLUT FiveK"
        case .adaintPPR10kA: return "AdaInt PPR10K A"
        case .adaintFivek: return "AdaInt FiveK"
        }
    }

    /// What the look does, not which network makes it. The network name stays in `title`.
    var shortLabel: String {
        switch self {
        case .adaintPPR10kA: return "Portrait"
        case .adaintFivek: return "Scenic"
        case .seplutFivek: return "Rich"
        case .seplutPPR10kA: return "Soft"
        case .ppr10kA: return "Local A"
        case .ppr10kB: return "Local B"
        case .ppr10kC: return "Local C"
        case .fivek: return "Local D"
        }
    }

    var summary: String {
        switch self {
        case .adaintPPR10kA: return "Bright, natural skin. Best for people."
        case .adaintFivek: return "Contrast and colour for landscapes, snow and travel."
        case .seplutFivek: return "Like Scenic, with cooler shadows."
        case .seplutPPR10kA: return "Lifted shadows, low contrast."
        case .ppr10kA: return "Cool and bright, adjusted region by region."
        case .ppr10kB: return "Subtle, close to the original."
        case .ppr10kC: return "Strong sky and colour, adjusted region by region."
        case .fivek: return "Strong contrast, adjusted region by region."
        }
    }

    /// Tooltip: result first, then network and licence.
    var helpText: String {
        "\(summary)\n\(title)" + (isResearchOnly ? " · non-commercial use only" : "")
    }

    /// RSFNet's authors allow academic, non-commercial use only. See MODELS.md.
    var isResearchOnly: Bool {
        switch self {
        case .ppr10kA, .ppr10kB, .ppr10kC, .fivek: return true
        default: return false
        }
    }

    var isAvailable: Bool {
        pc_ai_has_retouch_model(rawValue) != 0
    }

    /// Looks from Apache-2.0 networks. Only these are ever picked automatically while one is installed.
    static var primaryCases: [RSFNetStyle] {
        [.adaintPPR10kA, .adaintFivek, .seplutFivek, .seplutPPR10kA].filter { $0.isAvailable }
    }

    static var comparisonCases: [RSFNetStyle] {
        [.ppr10kA, .ppr10kB, .ppr10kC, .fivek].filter { $0.isAvailable }
    }

    /// Look the app picks by itself. RSFNet is a last resort when no other model file is installed.
    static func automatic(forPeople: Bool) -> RSFNetStyle? {
        let order: [RSFNetStyle] = forPeople
            ? [.adaintPPR10kA, .seplutPPR10kA, .adaintFivek, .ppr10kA]
            : [.adaintFivek, .seplutFivek, .adaintPPR10kA, .fivek]
        return order.first { $0.isAvailable }
    }

    static var availableCases: [RSFNetStyle] {
        allCases.filter { $0.isAvailable }
    }
}

enum AIEngine {
    static func initializeIfNeeded() -> Bool {
        if pc_ai_is_available() != 0 { return true }

        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Models", isDirectory: true))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Resources/Models", isDirectory: true))
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PhotoCat/Models", isDirectory: true)
        candidates.append(support)

        for dir in candidates {
            // Any one model is enough: an open-licence install leaves the restricted files out.
            let markers = ["lut_models", "rsfnet", "adaptive_photo_mobile_int8_qdq.onnx",
                           "image_adaptive_3dlut_classifier_srgb.onnx", "geoclip", "depth", "superres", "inpaint"]
            if markers.contains(where: { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }) {
                if dir.path.withCString({ pc_ai_init($0) }) == PC_OK {
                    return true
                }
            }
        }
        return false
    }

    static var isAvailable: Bool { pc_ai_is_available() != 0 }
    static var has3DLUTModel: Bool { pc_ai_has_3dlut_model() != 0 }
    static var hasGeoCLIP: Bool { pc_ai_has_geoclip() != 0 }
    static var hasAestheticModel: Bool { pc_ai_has_aesthetic_model() != 0 }
    static var hasRSFNet: Bool { pc_ai_has_rsfnet() != 0 }

    static func predictAesthetic(image: ManagedImage) -> Float? {
        var score: Float = 0
        guard pc_ai_predict_aesthetic(image.ptr, &score, nil) == PC_OK else { return nil }
        return score
    }

    static func estimateRetouchSliders(image: ManagedImage, style: Int32) -> pc_edit_params_t? {
        var fitted = pc_edit_params_t.makeDefault()
        guard pc_ai_estimate_retouch_sliders(image.ptr, style, &fitted) == PC_OK else { return nil }
        return fitted
    }

    static func clipEmbed(image: ManagedImage) -> [Float]? {
        var vec = [Float](repeating: 0, count: 768)
        let st = vec.withUnsafeMutableBufferPointer { buf in
            pc_ai_clip_embed(image.ptr, buf.baseAddress)
        }
        return st == PC_OK ? vec : nil
    }

    static func geolocate(image: ManagedImage) -> GeoPrediction? {
        var pred = pc_geo_prediction_t()
        guard pc_ai_geolocate(image.ptr, &pred) == PC_OK else { return nil }
        var coords: [(Double, Double)] = []
        var probs: [Float] = []
        coords.reserveCapacity(20)
        probs.reserveCapacity(20)
        withUnsafeBytes(of: pred.topk_coords) { raw in
            let fl = raw.bindMemory(to: Float.self)
            for i in 0..<20 {
                coords.append((Double(fl[i * 2]), Double(fl[i * 2 + 1])))
            }
        }
        withUnsafeBytes(of: pred.topk_probs) { raw in
            let fl = raw.bindMemory(to: Float.self)
            for i in 0..<20 {
                probs.append(fl[i])
            }
        }
        return GeoPrediction(
            lat: pred.lat,
            lon: pred.lon,
            confidence: pred.confidence,
            spreadKm: pred.spread_km,
            topkCoords: coords,
            topkProbs: probs
        )
    }

    static func predict(image: ManagedImage, styleID: Int32) -> AIPrediction? {
        var pred = pc_ai_prediction_t()
        guard pc_ai_predict_params(image.ptr, styleID, &pred) == PC_OK else { return nil }
        let probs = withUnsafeBytes(of: pred.scene_probs) { Array($0.bindMemory(to: Float.self)) }
        return AIPrediction(
            params: pred.params,
            chosenStyle: pred.chosen_style,
            sceneSummary: cString(pred.scene_summary),
            sceneProbs: probs
        )
    }

    static func generateAdaptiveCube(image: ManagedImage, to path: String) -> [Float]? {
        var w: [Float] = [0, 0, 0]
        let st = path.withCString { pc_ai_generate_adaptive_cube(image.ptr, $0, &w) }
        return st == PC_OK ? w : nil
    }
}

// MARK: - Managed C Image Handle

final class ManagedImage: @unchecked Sendable {
    let ptr: UnsafeMutablePointer<pc_image_t>

    init(_ ptr: UnsafeMutablePointer<pc_image_t>) {
        self.ptr = ptr
    }

    var width: Int { Int(ptr.pointee.width) }
    var isLinear: Bool { ptr.pointee.is_linear != 0 }
    var size: PhotoSize { PhotoSize(Int(ptr.pointee.width), Int(ptr.pointee.height)) }
    var height: Int { Int(ptr.pointee.height) }

    deinit {
        pc_image_free(ptr)
    }

    static func load(path: String, maxDim: Int32 = 1600, halfSizeRaw: Bool = true) -> ManagedImage? {
        var out: UnsafeMutablePointer<pc_image_t>?
        let st = path.withCString { pc_image_load($0, maxDim, halfSizeRaw ? 1 : 0, &out) }
        guard st == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    static func loadThumbnail(path: String, maxDim: Int32 = 320) -> ManagedImage? {
        var out: UnsafeMutablePointer<pc_image_t>?
        let st = path.withCString { pc_image_load_thumbnail($0, maxDim, &out) }
        guard st == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    static func loadFastPreview(path: String, maxDim: Int32 = 1400) -> ManagedImage? {
        var out: UnsafeMutablePointer<pc_image_t>?
        let st = path.withCString { pc_image_load_fast_preview($0, maxDim, &out) }
        guard st == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    func resized(maxDim: Int) -> ManagedImage? {
        let longest = max(width, height)
        guard longest > maxDim, longest > 0 else { return nil }
        let s = Double(maxDim) / Double(longest)
        let dw = max(1, Int((Double(width) * s).rounded()))
        let dh = max(1, Int((Double(height) * s).rounded()))
        var out: UnsafeMutablePointer<pc_image_t>?
        guard pc_image_resize(ptr, Int32(dw), Int32(dh), &out) == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    func toCGImage(showClipping: Bool = false, showFocusMask: Bool = false) -> CGImage? {
        var rgba: UnsafeMutablePointer<pc_rgba8_t>?
        guard pc_image_to_rgba8_ex(ptr, showClipping ? 1 : 0, showFocusMask ? 1 : 0, 0.14, &rgba) == PC_OK, let valid = rgba else { return nil }
        return makeCGImageOwning(valid)
    }

    func estimateWB(nx: Float, ny: Float) -> (temp: Float, tint: Float, sample: (Float, Float, Float))? {
        var temp: Float = 0
        var tint: Float = 0
        var rgb: [Float] = [0, 0, 0]
        guard pc_estimate_wb_from_point(ptr, nx, ny, &temp, &tint, &rgb) == PC_OK else { return nil }
        return (temp, tint, (rgb[0], rgb[1], rgb[2]))
    }

    func estimateAutoWB() -> (temp: Float, tint: Float)? {
        var temp: Float = 0
        var tint: Float = 0
        guard pc_estimate_auto_wb(ptr, &temp, &tint) == PC_OK else { return nil }
        return (temp, tint)
    }

    func extractPalette(count: Int = 5) -> [PaletteSwatch] {
        let c = max(1, min(8, count))
        var rgb = [Float](repeating: 0, count: c * 3)
        guard pc_extract_palette(ptr, Int32(c), &rgb) == PC_OK else { return [] }
        return (0..<c).map { i in
            PaletteSwatch(id: i, r: rgb[i * 3 + 0], g: rgb[i * 3 + 1], b: rgb[i * 3 + 2])
        }
    }

    func computeHistogram() -> HistogramData {
        var h = pc_histogram_t()
        pc_compute_histogram(ptr, &h)
        return HistogramData(raw: h)
    }

    func computeVectorscope() -> VectorscopeData {
        var grid = [UInt32](repeating: 0, count: 64 * 64)
        var maxV: UInt32 = 1
        pc_compute_vectorscope(ptr, &grid, &maxV)
        return VectorscopeData(grid: grid, maxCount: maxV)
    }

    func sampleHSL(nx: Float, ny: Float) -> (h: Float, s: Float, l: Float)? {
        var h: Float = 0, s: Float = 0, l: Float = 0
        guard pc_sample_hsl_at(ptr, nx, ny, &h, &s, &l) == PC_OK else { return nil }
        return (h, s, l)
    }

    func superResolution(scale: Int) -> ManagedImage? {
        guard scale == 2 || scale == 4 else { return nil }
        var out: UnsafeMutablePointer<pc_image_t>?
        guard pc_ai_super_resolution(ptr, Int32(scale), &out) == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    func analyzeScene() -> SceneAnalysis {
        var s = pc_scene_analysis_t()
        pc_analyze_scene(ptr, &s)
        return SceneAnalysis(raw: s)
    }

    func analyzePortrait(face: pc_face_geom_t) -> pc_portrait_analysis_t? {
        var f = face
        var out = pc_portrait_analysis_t()
        guard pc_portrait_analyze(ptr, &f, &out) == PC_OK else { return nil }
        return out
    }

    func process(paramsPtr: UnsafePointer<pc_edit_params_t>, applyCrop: Bool) -> ManagedImage? {
        SubjectMask.prepare(paramsPtr, source: self)
        var out: UnsafeMutablePointer<pc_image_t>?
        guard pc_process_image(ptr, paramsPtr, applyCrop ? 1 : 0, &out) == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }

    func process(params: pc_edit_params_t, applyCrop: Bool) -> ManagedImage? {
        withUnsafePointer(to: params) { ptr in
            process(paramsPtr: ptr, applyCrop: applyCrop)
        }
    }

    /// Fast path for slider drags; follow it with `process` for the exact result
    func processInteractive(params: pc_edit_params_t, applyCrop: Bool) -> ManagedImage? {
        withUnsafePointer(to: params) { pPtr in
            SubjectMask.prepare(pPtr, source: self)
            var out: UnsafeMutablePointer<pc_image_t>?
            guard pc_process_image_interactive(ptr, pPtr, applyCrop ? 1 : 0, &out) == PC_OK, let valid = out else { return nil }
            return ManagedImage(valid)
        }
    }

    func applyingGeometry(params: pc_edit_params_t, applyCrop: Bool) -> ManagedImage? {
        withUnsafePointer(to: params) { pPtr in
            var out: UnsafeMutablePointer<pc_image_t>?
            guard pc_image_apply_geometry_only(ptr, pPtr, applyCrop ? 1 : 0, &out) == PC_OK, let valid = out else { return nil }
            return ManagedImage(valid)
        }
    }

    func analyzeZones(params: pc_edit_params_t? = nil, subjectMaskID: UInt32 = 0) -> pc_auto_layers_report_t {
        var report = pc_auto_layers_report_t()
        if let p = params {
            withUnsafePointer(to: p) { pPtr in
                _ = pc_analyze_zones(ptr, pPtr, subjectMaskID, &report)
            }
        } else {
            _ = pc_analyze_zones(ptr, nil, subjectMaskID, &report)
        }
        return report
    }

    func generateAutoLayers(iso: Int, subjectMaskID: UInt32, face: pc_face_geom_t?, params: inout pc_edit_params_t) -> pc_auto_layers_report_t {
        var report = pc_auto_layers_report_t()
        if let f = face {
            withUnsafePointer(to: f) { fPtr in
                _ = pc_auto_generate_layers(ptr, Int32(iso), subjectMaskID, fPtr, &params, &report)
            }
        } else {
            _ = pc_auto_generate_layers(ptr, Int32(iso), subjectMaskID, nil, &params, &report)
        }
        return report
    }

    func renderTileCGImage(
        proxyRendered: ManagedImage?,
        params: pc_edit_params_t,
        normRect: CGRect,
        outMaxDim: Int = 640,
        showClipping: Bool = false,
        showFocusMask: Bool = false
    ) -> CGImage? {
        var p = params
        var rgba: UnsafeMutablePointer<pc_rgba8_t>?
        let st = pc_process_tile(
            ptr,
            proxyRendered?.ptr,
            &p,
            Float(normRect.origin.x),
            Float(normRect.origin.y),
            Float(normRect.size.width),
            Float(normRect.size.height),
            Int32(outMaxDim),
            showClipping ? 1 : 0,
            showFocusMask ? 1 : 0,
            &rgba
        )
        guard st == PC_OK, let valid = rgba else { return nil }
        return makeCGImageOwning(valid)
    }

    func renderZoomROICGImage(
        proxyRendered: ManagedImage?,
        frameMasks: ManagedZoomMasks? = nil,
        params: pc_edit_params_t,
        applyCrop: Bool = true,
        normRect: CGRect,
        showClipping: Bool = false,
        showFocusMask: Bool = false
    ) -> CGImage? {
        var p = params
        var rgba: UnsafeMutablePointer<pc_rgba8_t>?
        let st = pc_process_zoom_roi_ex(
            ptr,
            proxyRendered?.ptr,
            frameMasks?.ptr,
            &p,
            applyCrop ? 1 : 0,
            Float(normRect.origin.x),
            Float(normRect.origin.y),
            Float(normRect.size.width),
            Float(normRect.size.height),
            showClipping ? 1 : 0,
            showFocusMask ? 1 : 0,
            &rgba
        )
        guard st == PC_OK, let valid = rgba else { return nil }
        return makeCGImageOwning(valid)
    }

    func export(to path: String, options: pc_export_options_t, exif: pc_exif_t? = nil) -> pc_status_t {
        var opts = options
        return path.withCString { p in
            guard var ex = exif else { return pc_image_export(ptr, p, &opts) }
            return pc_image_export_ex(ptr, p, &opts, &ex)
        }
    }
}

/// Sky and depth masks of one edit, found on the whole photo for use in its zoomed details
final class ManagedZoomMasks: @unchecked Sendable {
    let ptr: OpaquePointer

    private init(_ ptr: OpaquePointer) { self.ptr = ptr }

    deinit { pc_zoom_masks_free(ptr) }

    /// nil when the edit has no such masks
    static func make(from source: ManagedImage, params: pc_edit_params_t, applyCrop: Bool) -> ManagedZoomMasks? {
        var p = params
        var out: OpaquePointer?
        guard pc_zoom_masks_create(source.ptr, &p, applyCrop ? 1 : 0, &out) == PC_OK, let valid = out else { return nil }
        return ManagedZoomMasks(valid)
    }
}

final class ManagedZoomSource: @unchecked Sendable {
    private let ptr: OpaquePointer

    private init(_ ptr: OpaquePointer) {
        self.ptr = ptr
    }

    var width: Int { Int(pc_zoom_source_width(ptr)) }
    var height: Int { Int(pc_zoom_source_height(ptr)) }

    deinit {
        pc_zoom_source_free(ptr)
    }

    static func open(path: String) -> ManagedZoomSource? {
        var out: OpaquePointer?
        let st = path.withCString { pc_zoom_source_open($0, &out) }
        guard st == PC_OK, let valid = out else { return nil }
        return ManagedZoomSource(valid)
    }

    func decodeROI(normRect: CGRect, outMaxDim: Int) -> ManagedImage? {
        var out: UnsafeMutablePointer<pc_image_t>?
        let st = pc_zoom_source_decode_roi(
            ptr,
            Float(normRect.origin.x),
            Float(normRect.origin.y),
            Float(normRect.size.width),
            Float(normRect.size.height),
            Int32(outMaxDim),
            &out
        )
        guard st == PC_OK, let valid = out else { return nil }
        return ManagedImage(valid)
    }
}

// MARK: - Demo Sample Image Generator (via C Encoder)

enum DemoPhotoGenerator {
    static func generateDemoSamples(in folder: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let specs: [(String, (Int, Int, Int, Int) -> (Float, Float, Float))] = [
            ("alpine_sunset.jpg", alpineScene),
            ("cyber_night.jpg", nightNeonScene),
            ("studio_portrait_tone.jpg", warmStudioScene)
        ]
        var urls: [URL] = []
        for (name, gen) in specs {
            let url = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                urls.append(url)
                continue
            }
            let w = 1280, h = 853
            var imgPtr: UnsafeMutablePointer<pc_image_t>?
            guard pc_image_create(Int32(w), Int32(h), &imgPtr) == PC_OK, let ptr = imgPtr else { continue }
            let img = ManagedImage(ptr)
            let buf = img.ptr.pointee.pixels!
            for y in 0..<h {
                for x in 0..<w {
                    let (r, g, b) = gen(x, y, w, h)
                    let i = (y * w + x) * 4
                    buf[i + 0] = min(max(r, 0), 1)
                    buf[i + 1] = min(max(g, 0), 1)
                    buf[i + 2] = min(max(b, 0), 1)
                    buf[i + 3] = 1
                }
            }
            let opts = pc_export_options_t(format: Int32(PC_EXPORT_JPEG), quality: 92, bit_depth: 8, resize_mode: 0, resize_value: 0, color_space: 0)
            if img.export(to: url.path, options: opts) == PC_OK {
                urls.append(url)
            }
        }
        return urls
    }

    private static func alpineScene(x: Int, y: Int, w: Int, h: Int) -> (Float, Float, Float) {
        let u = Float(x) / Float(w)
        let v = Float(y) / Float(h)
        // Sky gradient from deep zenith blue to warm horizon
        let skyR = 0.14 + 0.72 * powf(min(max(v / 0.58, 0), 1), 1.8)
        let skyG = 0.30 + 0.42 * powf(min(max(v / 0.58, 0), 1), 1.5)
        let skyB = 0.68 - 0.18 * powf(min(max(v / 0.58, 0), 1), 1.2)
        // Soft sun glow
        let sdx = (u - 0.72) * 1.4, sdy = (v - 0.36)
        let sun = expf(-(sdx * sdx + sdy * sdy) * 32.0)
        var r = skyR + sun * 0.65
        var g = skyG + sun * 0.48
        var b = skyB + sun * 0.15

        // Distant mountain ridge
        let m1 = 0.48 - 0.12 * sinf(u * 6.5 + 0.4) - 0.05 * sinf(u * 17.0)
        if v > m1 {
            let t = min(max((v - m1) / 0.25, 0), 1)
            r = 0.20 + t * 0.08 + sun * 0.10
            g = 0.26 + t * 0.06 + sun * 0.04
            b = 0.38 + t * 0.02
        }
        // Foreground forested ridge
        let m2 = 0.60 - 0.08 * cosf(u * 5.2 + 1.1) - 0.03 * sinf(u * 29.0) - 0.012 * cosf(u * 90.0)
        if v > m2 {
            let t = min(max((v - m2) / 0.35, 0), 1)
            let grain = 0.03 * sinf(u * 180.0 + v * 120.0)
            r = 0.08 + t * 0.09 + grain
            g = 0.22 + (1 - t) * 0.10 + grain
            b = 0.11 + t * 0.04
        }
        // Alpine lake reflection band
        if v > 0.78 {
            let rt = (v - 0.78) / 0.22
            let ripple = 0.03 * sinf(v * 240.0 + sinf(u * 40.0))
            r = (0.12 + sun * 0.45) * (1 - rt * 0.4) + ripple
            g = (0.24 + sun * 0.30) * (1 - rt * 0.35) + ripple
            b = (0.44 + sun * 0.10) * (1 - rt * 0.2) + ripple
        }
        return (r, g, b)
    }

    private static func nightNeonScene(x: Int, y: Int, w: Int, h: Int) -> (Float, Float, Float) {
        let u = Float(x) / Float(w)
        let v = Float(y) / Float(h)
        var r: Float = 0.04 + 0.04 * v
        var g: Float = 0.05 + 0.05 * v
        var b: Float = 0.12 + 0.10 * (1 - v)

        // Bokeh neon lights
        let orbs: [(Float, Float, Float, Float, Float, Float)] = [
            (0.24, 0.42, 24, 0.95, 0.20, 0.65),
            (0.52, 0.38, 18, 0.10, 0.85, 0.98),
            (0.76, 0.45, 28, 1.00, 0.55, 0.18),
            (0.38, 0.62, 34, 0.15, 0.75, 0.92),
            (0.65, 0.68, 22, 0.92, 0.18, 0.52),
            (0.18, 0.72, 42, 0.98, 0.68, 0.20)
        ]
        for o in orbs {
            let dx = (u - o.0) * 1.45, dy = v - o.1
            let glow = expf(-(dx * dx + dy * dy) * o.2) * 0.75
            r += o.3 * glow; g += o.4 * glow; b += o.5 * glow
        }
        // Subtle building silhouettes
        if v > 0.28 {
            let bw = Int(u * 14.0)
            let bTop = 0.30 + Float((bw * 37) % 19) * 0.018
            if v > bTop && v < 0.76 {
                let win = (Int(u * 180) % 7 == 2) && (Int(v * 120) % 6 == 2)
                if win {
                    r += 0.38; g += 0.32; b += 0.18
                } else {
                    r *= 0.22; g *= 0.24; b *= 0.30
                }
            }
        }
        return (r, g, b)
    }

    private static func warmStudioScene(x: Int, y: Int, w: Int, h: Int) -> (Float, Float, Float) {
        let u = Float(x) / Float(w)
        let v = Float(y) / Float(h)
        // Warm studio backdrop
        let bdx = (u - 0.5) * 1.2, bdy = v - 0.42
        let spot = expf(-(bdx * bdx + bdy * bdy) * 3.8)
        var r: Float = 0.16 + spot * 0.42
        var g: Float = 0.12 + spot * 0.26
        var b: Float = 0.11 + spot * 0.16

        // Warm sculpted portrait-like tonal sphere in center
        let cx = (u - 0.5) * 1.5, cy = v - 0.46
        let d2 = cx * cx + cy * cy
        if d2 < 0.085 {
            let nz = sqrtf(max(0, 0.085 - d2) / 0.085)
            let key = max(0, cx * -0.45 + (cy * -0.35) + nz * 0.85)
            r = 0.42 + key * 0.46
            g = 0.28 + key * 0.36
            b = 0.22 + key * 0.26
        }
        // Shoulders silhouette
        let sx = (u - 0.5) * 1.1, sy = v - 0.96
        if (sx * sx) / 0.22 + (sy * sy) / 0.11 < 1.0 {
            let edge = 0.12 * max(0, 1.0 - abs(sx) * 2.2)
            r = 0.11 + edge; g = 0.10 + edge * 0.8; b = 0.12 + edge * 0.7
        }
        return (r, g, b)
    }
}

// MARK: - Thread-safe SQLite3 Catalog Bridge

final class CatalogBridge: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "com.photocat.catalog", qos: .userInitiated)
    let dbURL: URL
    let thumbDirURL: URL
    /// False when the catalog database could not be opened: nothing is loaded and nothing will be saved
    var isOpen: Bool { handle != nil }
    /// Called on the main queue when an edit could not be written
    var onSaveFailed: (@MainActor () -> Void)?
    private let revisionLock = NSLock()
    private var editRevisions: [Int64: Int] = [:]

    static func editedThumbURL(photoID: Int64, thumbDir: URL) -> URL {
        thumbDir.appendingPathComponent("edit_\(photoID).jpg")
    }

    private func editRevision(_ id: Int64) -> Int {
        revisionLock.lock()
        defer { revisionLock.unlock() }
        return editRevisions[id] ?? 0
    }

    private func markEditsChanged(_ id: Int64) {
        revisionLock.lock()
        editRevisions[id, default: 0] += 1
        revisionLock.unlock()
    }

    /// Runs on `queue`, after the new edits are stored
    private func dropEditedThumb(_ id: Int64) {
        let url = Self.editedThumbURL(photoID: id, thumbDir: thumbDirURL)
        try? FileManager.default.removeItem(at: url)
        ThumbnailCache.shared.remove(forPath: url.path)
    }

    var backupDirURL: URL {
        dbURL.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    }

    /// Copies the catalog database to `backupDirURL` and keeps the newest `keep` copies.
    /// `onlyIfNoneToday` is for the daily copy at launch.
    @discardableResult
    func backup(onlyIfNoneToday: Bool = false, keep: Int = 10) async -> URL? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let h = self.handle else { cont.resume(returning: nil); return }
                let fm = FileManager.default
                let fmt = DateFormatter()
                fmt.locale = Locale(identifier: "en_US_POSIX")
                fmt.dateFormat = "yyyy-MM-dd-HHmmss"
                let stamp = fmt.string(from: Date())
                func copies() -> [String] {
                    ((try? fm.contentsOfDirectory(atPath: self.backupDirURL.path)) ?? [])
                        .filter { $0.hasPrefix("catalog-") && $0.hasSuffix(".sqlite3") }.sorted()
                }
                if onlyIfNoneToday, copies().contains(where: { $0.hasPrefix("catalog-" + stamp.prefix(10)) }) {
                    cont.resume(returning: nil)
                    return
                }
                try? fm.createDirectory(at: self.backupDirURL, withIntermediateDirectories: true)
                let dst = self.backupDirURL.appendingPathComponent("catalog-\(stamp).sqlite3")
                guard pc_catalog_backup(h, dst.path) == PC_OK else { cont.resume(returning: nil); return }
                for old in copies().dropLast(keep) {
                    try? fm.removeItem(at: self.backupDirURL.appendingPathComponent(old))
                }
                cont.resume(returning: dst)
            }
        }
    }

    /// Blocks until every write queued so far is on disk
    func waitForPendingWrites() {
        queue.sync {}
    }

    /// Asynchronously waits until every write queued so far (including dropEditedThumb) has finished
    func waitForPendingWritesAsync() async {
        await withCheckedContinuation { cont in
            queue.async { cont.resume() }
        }
    }

    func createVirtualCopy(photoID: Int64, copyName: String? = nil) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let h = self.handle else { cont.resume(returning: nil); return }
                var newID: Int64 = 0
                let st: pc_status_t
                if let name = copyName {
                    st = name.withCString { pc_catalog_create_virtual_copy(h, photoID, $0, &newID) }
                } else {
                    st = pc_catalog_create_virtual_copy(h, photoID, nil, &newID)
                }
                cont.resume(returning: (st == PC_OK && newID > 0) ? newID : nil)
            }
        }
    }

    /// True if the edited thumbnail is missing or older than the original one
    static func needsEditedThumbnail(_ photo: PhotoItem) -> Bool {
        guard let path = photo.editedThumbPath else { return false }
        func mtime(_ p: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: p))?[.modificationDate] as? Date
        }
        guard let orig = mtime(photo.thumbPath) else { return false }
        guard let edited = mtime(path) else { return true }
        return edited < orig
    }

    func renderEditedThumbnail(for photo: PhotoItem) async -> Bool {
        guard let path = photo.editedThumbPath else { return false }
        let rev = editRevision(photo.id)
        let (params, _, _) = await loadEdits(photoID: photo.id)
        guard !params.isIdentity,
              let src = ManagedImage.load(path: photo.thumbPath, maxDim: 0, halfSizeRaw: false) else { return false }
        var p = params
        SubjectMask.prepare(&p, source: src)
        guard let out = src.process(params: p, applyCrop: true) else { return false }
        let opts = pc_export_options_t(
            format: Int32(PC_EXPORT_JPEG), quality: 86, bit_depth: 8,
            resize_mode: Int32(PC_RESIZE_NONE), resize_value: 0, color_space: Int32(PC_CS_SRGB)
        )
        guard out.export(to: path, options: opts) == PC_OK else { return false }
        if editRevision(photo.id) != rev {
            // Edited again meanwhile: this render is already out of date
            try? FileManager.default.removeItem(atPath: path)
            ThumbnailCache.shared.remove(forPath: path)
            return false
        }
        if let cg = out.toCGImage() {
            let ns = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            ThumbnailCache.shared.store(ns, forPath: path)
        } else {
            ThumbnailCache.shared.remove(forPath: path)
        }
        return true
    }

    init(dbURL customDBURL: URL? = nil, thumbDirURL customThumbDir: URL? = nil) {
        if let customDBURL, let customThumbDir {
            try? FileManager.default.createDirectory(at: customDBURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: customThumbDir, withIntermediateDirectories: true)
            dbURL = customDBURL
            thumbDirURL = customThumbDir
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("PhotoCat", isDirectory: true)
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            dbURL = support.appendingPathComponent("catalog.sqlite3")
            thumbDirURL = support.appendingPathComponent("thumbs", isDirectory: true)
        }

        var ptr: OpaquePointer?
        let st = dbURL.path.withCString { dbp in
            thumbDirURL.path.withCString { tp in
                pc_catalog_open(dbp, tp, &ptr)
            }
        }
        if st == PC_OK {
            handle = ptr
        }
    }

    deinit {
        if let h = handle {
            pc_catalog_close(h)
        }
    }

    static func isSupportedPhotoPath(_ path: String) -> Bool {
        path.withCString { pc_is_supported_extension($0) != 0 }
    }

    static func prepareImport(path: String, thumbDir: String) -> (pc_exif_t, String)? {
        var exif = pc_exif_t()
        var thumbBuf = [CChar](repeating: 0, count: 1024)
        let st = path.withCString { p in
            thumbDir.withCString { td in
                pc_prepare_import(p, td, &exif, &thumbBuf, thumbBuf.count)
            }
        }
        guard st == PC_OK else { return nil }
        let thumbPath = thumbBuf.withUnsafeBufferPointer { buf in
            buf.baseAddress.map { String(cString: $0) } ?? ""
        }
        return (exif, thumbPath)
    }

    func upsertPrepared(path: String, exif: pc_exif_t, thumbPath: String) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var ex = exif
                var id: Int64 = 0
                let st = path.withCString { p in
                    thumbPath.withCString { tp in
                        pc_catalog_upsert_prepared(h, p, &ex, tp, &id)
                    }
                }
                ThumbnailCache.shared.remove(forPath: thumbPath)
                cont.resume(returning: st == PC_OK ? id : nil)
            }
        }
    }

    func importFiles(_ paths: [String], completion: @escaping @Sendable (Int) -> Void) {
        let thumbDir = thumbDirURL.path
        Task.detached(priority: .userInitiated) { [weak self] in
            var count = 0
            for p in paths {
                guard let (exif, thumbPath) = Self.prepareImport(path: p, thumbDir: thumbDir) else { continue }
                guard let self else { break }
                if await self.upsertPrepared(path: p, exif: exif, thumbPath: thumbPath) != nil {
                    count += 1
                }
            }
            completion(count)
        }
    }

    func importFolder(_ path: String, recursive: Bool = true, completion: @escaping @Sendable (Int) -> Void) {
        queue.async { [weak self] in
            guard let h = self?.handle else { completion(0); return }
            var imported: Int32 = 0
            _ = path.withCString { pc_catalog_import_folder(h, $0, recursive ? 1 : 0, nil, nil, &imported) }
            completion(Int(imported))
        }
    }

    func fetchPhotos(
        view: LibraryView,
        search: String,
        minRating: Int,
        flagFilter: Int,
        rawOnly: Bool,
        editedOnly: Bool,
        sortField: SortField,
        sortDesc: Bool
    ) async -> [PhotoItem] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: []); return }
                var q = pc_photo_query_t()
                switch view {
                case .all: q.view = Int32(PC_VIEW_ALL)
                case .recent: q.view = Int32(PC_VIEW_RECENT)
                case .favorites: q.view = Int32(PC_VIEW_FAVORITES)
                case .raw: q.view = Int32(PC_VIEW_RAW)
                case .edited: q.view = Int32(PC_VIEW_EDITED)
                case .picks: q.view = Int32(PC_VIEW_PICKS)
                case .rejected: q.view = Int32(PC_VIEW_REJECTED)
                case .folder(let path):
                    q.view = Int32(PC_VIEW_FOLDER)
                    writeCString(path, to: &q.folder_path)
                case .album(let id, _):
                    q.view = Int32(PC_VIEW_ALBUM)
                    q.album_id = id
                case .location(let label):
                    q.view = Int32(PC_VIEW_ALL)
                    writeCString(label, to: &q.location_filter)
                case .trip(let location, let startDate, let endDate, _):
                    q.view = Int32(PC_VIEW_ALL)
                    writeCString(location, to: &q.location_filter)
                    writeCString(startDate, to: &q.trip_start_date)
                    writeCString(endDate, to: &q.trip_end_date)
                case .aiCategory(let cat):
                    q.view = Int32(PC_VIEW_ALL)
                    writeCString(cat, to: &q.ai_category_filter)
                case .aiQuality(let key, _):
                    q.view = Int32(PC_VIEW_ALL)
                    writeCString(key, to: &q.ai_quality_filter)
                case .aiLighting(let light):
                    q.view = Int32(PC_VIEW_ALL)
                    writeCString(light, to: &q.ai_lighting_filter)
                }
                writeCString(search, to: &q.search)
                q.min_rating = Int32(minRating)
                q.flag_filter = Int32(flagFilter)
                q.raw_only = rawOnly ? 1 : 0
                q.edited_only = editedOnly ? 1 : 0
                q.sort_field = Int32(sortField.rawValue)
                q.sort_desc = sortDesc ? 1 : 0

                var recs: UnsafeMutablePointer<pc_photo_record_t>?
                var cnt: Int32 = 0
                if pc_catalog_query_photos(h, &q, &recs, &cnt) == PC_OK, let ptr = recs {
                    let items = (0..<Int(cnt)).map { PhotoItem(record: ptr[$0]) }
                    pc_free_records(ptr)
                    cont.resume(returning: items)
                } else {
                    cont.resume(returning: [])
                }
            }
        }
    }

    func fetchSidebarData() async -> (SidebarCounts, [FolderItem], [AlbumItem]) {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: (SidebarCounts(), [], [])); return }
                var a: Int32 = 0, r: Int32 = 0, f: Int32 = 0, rw: Int32 = 0, ed: Int32 = 0, pk: Int32 = 0, rj: Int32 = 0
                pc_catalog_get_counts(h, &a, &r, &f, &rw, &ed, &pk, &rj)
                let counts = SidebarCounts(all: Int(a), recent: Int(r), favorites: Int(f), raw: Int(rw), edited: Int(ed), picks: Int(pk), rejected: Int(rj))

                var folders: [FolderItem] = []
                var fptr: UnsafeMutablePointer<pc_folder_record_t>?
                var fcnt: Int32 = 0
                if pc_catalog_list_folders(h, &fptr, &fcnt) == PC_OK, let fp = fptr {
                    folders = (0..<Int(fcnt)).map { FolderItem(path: cString(fp[$0].path), name: cString(fp[$0].name), count: Int(fp[$0].photo_count)) }
                    pc_free_records(fp)
                }

                var albums: [AlbumItem] = []
                var aptr: UnsafeMutablePointer<pc_album_record_t>?
                var acnt: Int32 = 0
                if pc_catalog_list_albums(h, &aptr, &acnt) == PC_OK, let ap = aptr {
                    albums = (0..<Int(acnt)).map { AlbumItem(id: ap[$0].id, name: cString(ap[$0].name), count: Int(ap[$0].photo_count)) }
                    pc_free_records(ap)
                }
                cont.resume(returning: (counts, folders, albums))
            }
        }
    }

    func fetchPresets() async -> [PresetItem] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: []); return }
                var ptr: UnsafeMutablePointer<pc_preset_record_t>?
                var cnt: Int32 = 0
                if pc_catalog_list_presets(h, &ptr, &cnt) == PC_OK, let p = ptr {
                    let items = (0..<Int(cnt)).map { PresetItem(record: p[$0]) }
                    pc_free_records(p)
                    cont.resume(returning: items)
                } else {
                    cont.resume(returning: [])
                }
            }
        }
    }

    func loadEdits(photoID: Int64) async -> (pc_edit_params_t, Int64, Float) {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: (.makeDefault(), 0, 1.0)); return }
                var p = pc_edit_params_t.makeDefault()
                var pid: Int64 = 0
                var amt: Float = 1.0
                pc_catalog_load_edits(h, photoID, &p, &pid, &amt)
                cont.resume(returning: (p, pid, amt))
            }
        }
    }

    func saveEdits(photoID: Int64, params: pc_edit_params_t, presetID: Int64, presetAmount: Float) {
        markEditsChanged(photoID)
        queue.async { [weak self] in
            guard let self else { return }
            var p = params
            if let h = self.handle, pc_catalog_save_edits(h, photoID, &p, presetID, presetAmount) == PC_OK {
                self.dropEditedThumb(photoID)
            } else if let report = self.onSaveFailed {
                DispatchQueue.main.async { MainActor.assumeIsolated { report() } }
            }
        }
    }

    func setRating(photoID: Int64, rating: Int) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_set_rating(h, photoID, Int32(rating))
        }
    }

    func setFlag(photoID: Int64, flag: Int) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_set_flag(h, photoID, Int32(flag))
        }
    }

    func setFavorite(photoID: Int64, isFavorite: Bool) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_set_favorite(h, photoID, isFavorite ? 1 : 0)
        }
    }

    func removePhoto(photoID: Int64) {
        queue.async { [weak self] in
            guard let self, let h = self.handle else { return }
            pc_catalog_remove_photo(h, photoID)
            self.dropEditedThumb(photoID)
        }
    }

    func createAlbum(name: String) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var id: Int64 = 0
                let st = name.withCString { pc_catalog_create_album(h, $0, &id) }
                cont.resume(returning: st == PC_OK ? id : nil)
            }
        }
    }

    func deleteAlbum(id: Int64) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_delete_album(h, id)
        }
    }

    func addPhoto(_ photoID: Int64, toAlbum albumID: Int64) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_add_photo_to_album(h, albumID, photoID)
        }
    }

    func removePhoto(_ photoID: Int64, fromAlbum albumID: Int64) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_remove_photo_from_album(h, albumID, photoID)
        }
    }

    func savePreset(name: String, category: String, tags: String, description: String, params: pc_edit_params_t) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var p = params
                var id: Int64 = 0
                let st = name.withCString { n in
                    category.withCString { c in
                        tags.withCString { t in
                            description.withCString { d in
                                pc_catalog_save_preset(h, n, c, t, d, &p, &id)
                            }
                        }
                    }
                }
                cont.resume(returning: st == PC_OK ? id : nil)
            }
        }
    }

    func deletePreset(id: Int64) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_delete_preset(h, id)
        }
    }

    func setPresetFavorite(id: Int64, isFavorite: Bool) {
        queue.async { [weak self] in
            guard let h = self?.handle else { return }
            pc_catalog_set_preset_favorite(h, id, isFavorite ? 1 : 0)
        }
    }

    func fetchSnapshots(photoID: Int64) async -> [SnapshotItem] {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: []); return }
                var ptr: UnsafeMutablePointer<pc_snapshot_record_t>?
                var count: Int32 = 0
                var result: [SnapshotItem] = []
                if pc_catalog_list_snapshots(h, photoID, &ptr, &count) == PC_OK, let base = ptr {
                    for i in 0..<Int(count) {
                        result.append(SnapshotItem(record: base[i]))
                    }
                    pc_free_records(base)
                }
                cont.resume(returning: result)
            }
        }
    }

    func createSnapshot(photoID: Int64, name: String, params: pc_edit_params_t) async -> Int64? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var p = params
                var id: Int64 = 0
                let st = name.withCString { n in
                    pc_catalog_create_snapshot(h, photoID, n, &p, &id)
                }
                cont.resume(returning: st == PC_OK ? id : nil)
            }
        }
    }

    func deleteSnapshot(id: Int64) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                pc_catalog_delete_snapshot(h, id)
                cont.resume()
            }
        }
    }

    func fetchLocationsAndTrips() async -> ([LocationItem], [TripItem]) {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: ([], [])); return }
                var locs: [LocationItem] = []
                var lptr: UnsafeMutablePointer<pc_location_group_t>?
                var lcnt: Int32 = 0
                if pc_catalog_list_locations(h, &lptr, &lcnt) == PC_OK, let lp = lptr {
                    locs = (0..<Int(lcnt)).map { i in
                        let r = lp[i]
                        return LocationItem(
                            label: cString(r.label),
                            country: cString(r.country),
                            city: cString(r.city),
                            lat: r.lat,
                            lon: r.lon,
                            count: Int(r.count),
                            aiCount: Int(r.ai_count)
                        )
                    }
                    pc_free_records(lp)
                }

                var trips: [TripItem] = []
                var tptr: UnsafeMutablePointer<pc_trip_group_t>?
                var tcnt: Int32 = 0
                if pc_catalog_list_trips(h, &tptr, &tcnt) == PC_OK, let tp = tptr {
                    trips = (0..<Int(tcnt)).map { i in
                        let r = tp[i]
                        return TripItem(
                            title: cString(r.title),
                            locationLabel: cString(r.location_label),
                            startDate: cString(r.start_date),
                            endDate: cString(r.end_date),
                            lat: r.lat,
                            lon: r.lon,
                            count: Int(r.count)
                        )
                    }
                    pc_free_records(tp)
                }
                cont.resume(returning: (locs, trips))
            }
        }
    }

    func setPhotoLocation(
        photoID: Int64,
        lat: Double,
        lon: Double,
        geoSource: Int,
        confidence: Float,
        country: String,
        city: String,
        label: String
    ) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                country.withCString { cc in
                    city.withCString { ci in
                        label.withCString { lb in
                            _ = pc_catalog_set_photo_location(h, photoID, lat, lon, Int32(geoSource), confidence, cc, ci, lb)
                        }
                    }
                }
                cont.resume()
            }
        }
    }

    func clearPhotoLocation(photoID: Int64) async {
        await clearPhotoLocations(photoIDs: [photoID])
    }

    func clearPhotoLocations(photoIDs: Set<Int64>) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                for id in photoIDs {
                    _ = pc_catalog_clear_photo_location(h, id)
                }
                cont.resume()
            }
        }
    }

    func addGeoPrototype(
        embed: [Float],
        lat: Double,
        lon: Double,
        country: String,
        city: String,
        label: String
    ) async {
        guard embed.count == 768 else { return }
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                embed.withUnsafeBufferPointer { buf in
                    country.withCString { cc in
                        city.withCString { ci in
                            label.withCString { lb in
                                _ = pc_catalog_geo_proto_add(h, buf.baseAddress, lat, lon, cc, ci, lb)
                            }
                        }
                    }
                }
                cont.resume()
            }
        }
    }

    func matchGeoPrototype(embed: [Float], minCosine: Float = 0.68) async -> GeoProtoMatch? {
        guard embed.count == 768 else { return nil }
        return await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var m = pc_geo_proto_match_t()
                let st = embed.withUnsafeBufferPointer { buf in
                    pc_catalog_geo_proto_match(h, buf.baseAddress, minCosine, &m)
                }
                if st == PC_OK && m.found != 0 {
                    cont.resume(returning: GeoProtoMatch(
                        found: true,
                        similarity: m.similarity,
                        lat: m.lat,
                        lon: m.lon,
                        country: cString(m.country),
                        city: cString(m.city),
                        label: cString(m.label)
                    ))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    func geoPrototypeCount() async -> Int {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: 0); return }
                cont.resume(returning: Int(pc_catalog_geo_proto_count(h)))
            }
        }
    }

    func clearGeoPrototypes() async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                _ = pc_catalog_geo_proto_clear(h)
                cont.resume()
            }
        }
    }

    func setPhotoAI(photoID: Int64, ai: pc_photo_ai_t) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                var rec = ai
                _ = pc_catalog_set_photo_ai(h, photoID, &rec)
                cont.resume()
            }
        }
    }

    func clearPhotoAI(photoIDs: Set<Int64>) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                for id in photoIDs {
                    _ = pc_catalog_clear_photo_ai(h, id)
                }
                cont.resume()
            }
        }
    }

    func fetchAIData() async -> ([AIGroupItem], AISummary) {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: ([], AISummary())); return }
                var groups: [AIGroupItem] = []
                var gptr: UnsafeMutablePointer<pc_ai_group_t>?
                var gcnt: Int32 = 0
                if pc_catalog_list_ai_categories(h, &gptr, &gcnt) == PC_OK, let gp = gptr {
                    groups = (0..<Int(gcnt)).map { i in
                        AIGroupItem(label: cString(gp[i].label), count: Int(gp[i].photo_count))
                    }
                    pc_free_records(gp)
                }
                var sum = pc_ai_summary_t()
                _ = pc_catalog_get_ai_summary(h, &sum)
                let summary = AISummary(
                    analyzed: Int(sum.analyzed_count),
                    best: Int(sum.best_count),
                    blurry: Int(sum.blurry_count),
                    blinked: Int(sum.blinked_count),
                    duplicates: Int(sum.duplicates_count),
                    burstGroups: Int(sum.burst_groups_count)
                )
                cont.resume(returning: (groups, summary))
            }
        }
    }

    func clearEdits(photoIDs: Set<Int64>) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let self, let h = self.handle else { cont.resume(); return }
                var def = pc_edit_params_t.makeDefault()
                for id in photoIDs {
                    self.markEditsChanged(id)
                    _ = pc_catalog_save_edits(h, id, &def, 0, 1.0)
                    self.dropEditedThumb(id)
                }
                cont.resume()
            }
        }
    }

    func setFavorite(_ isFavorite: Bool, photoIDs: Set<Int64>) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                for id in photoIDs {
                    _ = pc_catalog_set_favorite(h, id, isFavorite ? 1 : 0)
                }
                cont.resume()
            }
        }
    }

    func geoCacheGet(lat: Double, lon: Double) async -> (country: String, city: String, label: String)? {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(returning: nil); return }
                var c = [CChar](repeating: 0, count: 64)
                var ci = [CChar](repeating: 0, count: 96)
                var lb = [CChar](repeating: 0, count: 160)
                let st = pc_catalog_geo_cache_get(h, lat, lon, &c, 64, &ci, 96, &lb, 160)
                if st == PC_OK {
                    let cs = String(cString: c)
                    let cis = String(cString: ci)
                    let lbs = String(cString: lb)
                    cont.resume(returning: (cs, cis, lbs))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    func geoCachePut(lat: Double, lon: Double, country: String, city: String, label: String) async {
        await withCheckedContinuation { cont in
            queue.async { [weak self] in
                guard let h = self?.handle else { cont.resume(); return }
                country.withCString { cc in
                    city.withCString { ci in
                        label.withCString { lb in
                            _ = pc_catalog_geo_cache_put(h, lat, lon, cc, ci, lb)
                        }
                    }
                }
                cont.resume()
            }
        }
    }
}

// MARK: - Cached Reverse Geocoder (CLGeocoder + SQLite 5.5km grid cache)

enum ReverseGeocoder {
    static func resolve(lat: Double, lon: Double, catalog: CatalogBridge) async -> (country: String, city: String, label: String) {
        if let cached = await catalog.geoCacheGet(lat: lat, lon: lon), !cached.label.isEmpty {
            return cached
        }
        let loc = CLLocation(latitude: lat, longitude: lon)
        let geocoder = CLGeocoder()
        do {
            try? await Task.sleep(nanoseconds: 350_000_000)
            let marks = try await geocoder.reverseGeocodeLocation(loc)
            if let p = marks.first {
                let country = p.country ?? ""
                let city = p.locality ?? p.subAdministrativeArea ?? p.administrativeArea ?? p.ocean ?? ""
                let label: String
                if !city.isEmpty && !country.isEmpty {
                    label = "\(city), \(country)"
                } else if !city.isEmpty {
                    label = city
                } else if !country.isEmpty {
                    label = country
                } else {
                    label = String(format: "%.2f°, %.2f°", lat, lon)
                }
                await catalog.geoCachePut(lat: lat, lon: lon, country: country, city: city, label: label)
                return (country, city, label)
            }
        } catch {
            // Offline or rate-limited fallback
        }
        let fallback = String(format: "%.2f°, %.2f°", lat, lon)
        return ("", "", fallback)
    }
}

enum PhotoCatGPU {
    static var isAvailable: Bool {
        pc_gpu_is_available() != 0
    }

    static var deviceName: String {
        String(cString: pc_gpu_device_name())
    }
}
