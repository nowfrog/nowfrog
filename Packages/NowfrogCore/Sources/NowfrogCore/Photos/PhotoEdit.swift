import Foundation

// Non-destructive edits, like Apple Photos: the original on Google Drive is never changed by the app. An edit is a
// recipe kept on the phone (`Documents/Photos/edits/<id>.json`, in the backup) and on Drive
// (`<library>/.nowfrog/edits/<id>.json`, plus `<id>.jpg`, a full-resolution render, when pixels change). The PC script
// writes date, location and rotation into the original on its next run and publishes per photo
// `"edit": {"metaVersion": N, "render": "<id>.jpg"}` in manifest.json; until then the app overlays them itself.
//
// The file format is shared with the PC script (tools/photos) and fixed:
// {"v":1, "id", "path", "updated", "metaVersion", "date", "location", "rotate", "render", "recipe", "videoTrim"}
// plus "originalDate" / "originalLocation", present once the date / location was first changed (null = the original
// had none; the script ignores them: it keeps an untouched copy in `.nowfrog/originals` and rebuilds every applied
// version from it). `rotate` is degrees clockwise from the original as displayed (0/90/180/270), applied by the script
// (losslessly) only when there is no render. `metaVersion` grows by one on every change of date, location, rotation or
// of whether there is a render. Revert = the app trashes `<id>.json` and `<id>.jpg`; the script then restores the copy.

/// A place: latitude and longitude in degrees (WGS 84).
public struct PhotoEditLocation: Codable, Sendable, Hashable {
    public var lat: Double
    public var lon: Double

    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    /// Inside the valid ranges (and finite).
    public var isValid: Bool { lat.isFinite && lon.isFinite && abs(lat) <= 90 && abs(lon) <= 180 }
}

/// The part of a video that plays (seconds from the start); the file itself is never cut.
public struct PhotoVideoTrim: Codable, Sendable, Hashable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

/// A rectangle in fractions (0…1) of an image, origin top-left.
public struct PhotoEditRect: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public static let full = PhotoEditRect(x: 0, y: 0, w: 1, h: 1)

    /// Clamped inside the unit square, at least 2% on each side.
    public var clamped: PhotoEditRect {
        let w = min(max(self.w, 0.02), 1), h = min(max(self.h, 0.02), 1)
        return PhotoEditRect(x: min(max(x, 0), 1 - w), y: min(max(y, 0), 1 - h), w: w, h: h)
    }

    public var isFull: Bool { abs(x) < 1e-6 && abs(y) < 1e-6 && abs(w - 1) < 1e-6 && abs(h - 1) < 1e-6 }
}

/// The light, colour and detail sliders, in Apple's order. Values are fractions of the slider (Apple's −100…100 is
/// −1…1); 0 is unchanged.
public enum PhotoAdjustment: String, Codable, Sendable, CaseIterable, Identifiable {
    case exposure, brilliance, highlights, shadows, contrast, brightness, blackPoint
    case saturation, vibrance, warmth, tint
    case sharpness, definition, noiseReduction, vignette

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .exposure: return "Exposure"
        case .brilliance: return "Brilliance"
        case .highlights: return "Highlights"
        case .shadows: return "Shadows"
        case .contrast: return "Contrast"
        case .brightness: return "Brightness"
        case .blackPoint: return "Black Point"
        case .saturation: return "Saturation"
        case .vibrance: return "Vibrance"
        case .warmth: return "Warmth"
        case .tint: return "Tint"
        case .sharpness: return "Sharpness"
        case .definition: return "Definition"
        case .noiseReduction: return "Noise Reduction"
        case .vignette: return "Vignette"
        }
    }

    public var symbol: String {
        switch self {
        case .exposure: return "plusminus.circle"
        case .brilliance: return "sun.lefthalf.filled"
        case .highlights: return "circle.lefthalf.striped.horizontal"
        case .shadows: return "circle.righthalf.filled"
        case .contrast: return "circle.lefthalf.filled"
        case .brightness: return "sun.max"
        case .blackPoint: return "circle.fill"
        case .saturation: return "drop.halffull"
        case .vibrance: return "camera.filters"
        case .warmth: return "thermometer.medium"
        case .tint: return "eyedropper.halffull"
        case .sharpness: return "triangle.lefthalf.filled"
        case .definition: return "righttriangle.fill"
        case .noiseReduction: return "circle.dotted"
        case .vignette: return "smallcircle.filled.circle"
        }
    }

    /// The slider's range: one-sided sliders (sharpness, definition, noise reduction) start at 0.
    public var range: ClosedRange<Double> {
        switch self {
        case .sharpness, .definition, .noiseReduction: return 0...1
        default: return -1...1
        }
    }
}

/// Apple's filters.
public enum PhotoFilterPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case vivid, vividWarm, vividCool, dramatic, dramaticWarm, dramaticCool, mono, silvertone, noir

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .vivid: return "Vivid"
        case .vividWarm: return "Vivid Warm"
        case .vividCool: return "Vivid Cool"
        case .dramatic: return "Dramatic"
        case .dramaticWarm: return "Dramatic Warm"
        case .dramaticCool: return "Dramatic Cool"
        case .mono: return "Mono"
        case .silvertone: return "Silvertone"
        case .noir: return "Noir"
        }
    }
}

/// A text label drawn on the photo (Markup › Add Text): centre and size are fractions of the edited image.
public struct PhotoMarkupText: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var text: String
    public var x: Double
    public var y: Double
    /// Font size as a fraction of the image's shorter side.
    public var size: Double
    /// "#RRGGBB" (or "#RRGGBBAA").
    public var color: String

    public init(id: String = UUID().uuidString, text: String, x: Double, y: Double, size: Double = 0.06, color: String = "#FFFFFF") {
        self.id = id
        self.text = text
        self.x = x
        self.y = y
        self.size = size
        self.color = color
    }
}

/// Markup over the edited image: a PencilKit drawing (its `dataRepresentation`, base64) made on a canvas `canvasW` ×
/// `canvasH` points that showed the whole edited image, and text labels.
public struct PhotoMarkup: Codable, Sendable, Hashable {
    public var drawing: String?
    public var canvasW: Double
    public var canvasH: Double
    public var texts: [PhotoMarkupText]

    public init(drawing: String? = nil, canvasW: Double = 0, canvasH: Double = 0, texts: [PhotoMarkupText] = []) {
        self.drawing = drawing
        self.canvasW = canvasW
        self.canvasH = canvasH
        self.texts = texts
    }

    public var isEmpty: Bool { (drawing ?? "").isEmpty && texts.allSatisfy { $0.text.trimmingCharacters(in: .whitespaces).isEmpty } }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        drawing = try c.decodeIfPresent(String.self, forKey: .drawing)
        canvasW = try c.decodeIfPresent(Double.self, forKey: .canvasW) ?? 0
        canvasH = try c.decodeIfPresent(Double.self, forKey: .canvasH) ?? 0
        texts = (try? c.decodeIfPresent([PhotoMarkupText].self, forKey: .texts)) ?? nil ?? []
    }
}

/// One uploaded state of the metadata: version, rotation, and whether a render went with it (the script rotates the
/// original only when there is none).
public struct PhotoEditRotationLog: Codable, Sendable, Hashable {
    public var v: Int
    public var r: Int
    public var render: Bool

    public init(v: Int, r: Int, render: Bool) {
        self.v = v
        self.r = r
        self.render = render
    }
}

/// The app's own part of the edit file (`recipe`): pixel edits in Apple's order (geometry after the lossless rotation:
/// flip, straighten, perspective, crop; then auto, adjustments, filter; markup on top), plus bookkeeping.
public struct PhotoEditRecipe: Codable, Sendable, Hashable {
    public var flipH: Bool
    /// Degrees, −45…45 (positive turns the photo clockwise).
    public var straighten: Double
    /// Perspective, −1…1 (Apple's Vertical and Horizontal).
    public var vertical: Double
    public var horizontal: Double
    /// The crop in fractions of the image after rotation, flip, straighten and perspective; nil = no crop.
    public var crop: PhotoEditRect?
    /// The crop aspect the editor last used ("freeform", "original", "square", "4:3", "16:9", "9:16", …): UI only.
    public var aspect: String?
    public var auto: Bool
    /// `PhotoAdjustment` raw value → value; zeros are not stored.
    public var adjust: [String: Double]
    public var filter: PhotoFilterPreset?
    /// 0…1 (1 = the filter's full strength).
    public var filterAmount: Double
    public var markup: PhotoMarkup?
    /// The edited location's place name ("Taormina, IT"), looked up on the phone.
    public var place: String?
    /// The metadata states uploaded (see `PhotoEdit.baseRotation`), oldest first.
    public var rotations: [PhotoEditRotationLog]
    /// Written by Revert to Original after the script had changed the original: the file only asks the script to write
    /// the original values back, and is removed once the manifest shows it applied.
    public var restore: Bool

    public init(flipH: Bool = false, straighten: Double = 0, vertical: Double = 0, horizontal: Double = 0, crop: PhotoEditRect? = nil,
                aspect: String? = nil, auto: Bool = false, adjust: [String: Double] = [:], filter: PhotoFilterPreset? = nil,
                filterAmount: Double = 1, markup: PhotoMarkup? = nil, place: String? = nil, rotations: [PhotoEditRotationLog] = [],
                restore: Bool = false) {
        self.flipH = flipH
        self.straighten = straighten
        self.vertical = vertical
        self.horizontal = horizontal
        self.crop = crop
        self.aspect = aspect
        self.auto = auto
        self.adjust = adjust
        self.filter = filter
        self.filterAmount = filterAmount
        self.markup = markup
        self.place = place
        self.rotations = rotations
        self.restore = restore
    }

    public func value(_ a: PhotoAdjustment) -> Double { adjust[a.rawValue] ?? 0 }

    /// Sets a slider (clamped to its range; 0 removes it).
    public mutating func set(_ a: PhotoAdjustment, _ v: Double) {
        let c = min(max(v, a.range.lowerBound), a.range.upperBound)
        adjust[a.rawValue] = abs(c) < 0.0005 ? nil : c
    }

    /// The geometry other than the lossless rotation changes pixels.
    public var hasGeometry: Bool {
        flipH || abs(straighten) > 0.001 || abs(vertical) > 0.001 || abs(horizontal) > 0.001 || !(crop?.isFull ?? true)
    }

    public var hasAdjustments: Bool { auto || adjust.values.contains { abs($0) >= 0.0005 } || (filter != nil && filterAmount > 0.001) }

    /// Any edit that needs a render (everything but rotation, date, location and trim).
    public var changesPixels: Bool { hasGeometry || hasAdjustments || !(markup?.isEmpty ?? true) }

    /// The same recipe without the pixel edits (bookkeeping kept).
    public var withoutPixelEdits: PhotoEditRecipe {
        PhotoEditRecipe(place: place, rotations: rotations)
    }

    enum CodingKeys: String, CodingKey {
        case flipH, straighten, vertical, horizontal, crop, aspect, auto, adjust, filter, filterAmount, markup, place, rotations, restore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flipH = (try? c.decodeIfPresent(Bool.self, forKey: .flipH)) ?? nil ?? false
        straighten = (try? c.decodeIfPresent(Double.self, forKey: .straighten)) ?? nil ?? 0
        vertical = (try? c.decodeIfPresent(Double.self, forKey: .vertical)) ?? nil ?? 0
        horizontal = (try? c.decodeIfPresent(Double.self, forKey: .horizontal)) ?? nil ?? 0
        crop = (try? c.decodeIfPresent(PhotoEditRect.self, forKey: .crop)) ?? nil
        aspect = (try? c.decodeIfPresent(String.self, forKey: .aspect)) ?? nil
        auto = (try? c.decodeIfPresent(Bool.self, forKey: .auto)) ?? nil ?? false
        adjust = ((try? c.decodeIfPresent([String: Double].self, forKey: .adjust)) ?? nil ?? [:]).filter { PhotoAdjustment(rawValue: $0.key) != nil }
        filter = (try? c.decodeIfPresent(PhotoFilterPreset.self, forKey: .filter)) ?? nil
        filterAmount = (try? c.decodeIfPresent(Double.self, forKey: .filterAmount)) ?? nil ?? 1
        markup = (try? c.decodeIfPresent(PhotoMarkup.self, forKey: .markup)) ?? nil
        place = (try? c.decodeIfPresent(String.self, forKey: .place)) ?? nil
        rotations = (try? c.decodeIfPresent([PhotoEditRotationLog].self, forKey: .rotations)) ?? nil ?? []
        restore = (try? c.decodeIfPresent(Bool.self, forKey: .restore)) ?? nil ?? false
    }

    /// Only what differs from the defaults.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if flipH { try c.encode(true, forKey: .flipH) }
        if straighten != 0 { try c.encode(straighten, forKey: .straighten) }
        if vertical != 0 { try c.encode(vertical, forKey: .vertical) }
        if horizontal != 0 { try c.encode(horizontal, forKey: .horizontal) }
        if let crop, !crop.isFull { try c.encode(crop, forKey: .crop) }
        try c.encodeIfPresent(aspect, forKey: .aspect)
        if auto { try c.encode(true, forKey: .auto) }
        if !adjust.isEmpty { try c.encode(adjust, forKey: .adjust) }
        try c.encodeIfPresent(filter, forKey: .filter)
        if filter != nil, filterAmount != 1 { try c.encode(filterAmount, forKey: .filterAmount) }
        if let markup, !markup.isEmpty { try c.encode(markup, forKey: .markup) }
        try c.encodeIfPresent(place, forKey: .place)
        if !rotations.isEmpty { try c.encode(rotations, forKey: .rotations) }
        if restore { try c.encode(true, forKey: .restore) }
    }
}

/// `manifest.json` per photo: what the PC script applied (the metadata version it wrote into the original) and the
/// render its thumbnail was made from.
public struct PhotoManifestEdit: Codable, Sendable, Hashable {
    public var metaVersion: Int
    public var render: String?

    public init(metaVersion: Int, render: String? = nil) {
        self.metaVersion = metaVersion
        self.render = render
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metaVersion = (try? c.decodeIfPresent(Int.self, forKey: .metaVersion)) ?? nil ?? 0
        render = (try? c.decodeIfPresent(String.self, forKey: .render)) ?? nil
    }
}

/// One photo's edit file (`.nowfrog/edits/<id>.json`).
public struct PhotoEdit: Sendable, Hashable, Identifiable {
    public static let formatVersion = 1

    public var v: Int
    public var id: String
    /// The original's manifest path (`2019/2019-08-14_183205.jpg`).
    public var path: String
    /// ISO 8601, UTC.
    public var updated: String
    public var metaVersion: Int
    /// Local wall-clock time `YYYY-MM-DDTHH:MM:SS`; nil = not changed.
    public var date: String?
    public var location: PhotoEditLocation?
    /// Clockwise, 0/90/180/270, relative to the unedited original.
    public var rotate: Int
    /// `<id>.jpg` when the pixels changed (`recipe.changesPixels`), else nil.
    public var render: String?
    public var recipe: PhotoEditRecipe
    public var videoTrim: PhotoVideoTrim?
    /// The original's date before the first change (`.some(nil)` = it had none); nil = the date was never changed.
    public var originalDate: String??
    public var originalLocation: PhotoEditLocation??

    public init(id: String, path: String, updated: String = "", metaVersion: Int = 0, date: String? = nil,
                location: PhotoEditLocation? = nil, rotate: Int = 0, render: String? = nil, recipe: PhotoEditRecipe = PhotoEditRecipe(),
                videoTrim: PhotoVideoTrim? = nil, originalDate: String?? = nil, originalLocation: PhotoEditLocation?? = nil) {
        self.v = Self.formatVersion
        self.id = id
        self.path = path
        self.updated = updated
        self.metaVersion = metaVersion
        self.date = date
        self.location = location
        self.rotate = rotate
        self.render = render
        self.recipe = recipe
        self.videoTrim = videoTrim
        self.originalDate = originalDate
        self.originalLocation = originalLocation
    }

    /// A photo id usable as a Drive / disk file name (`<id>.json`, `<id>.jpg`).
    public static func isSafeID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 128 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public var jsonName: String { id + ".json" }
    public var renderName: String { id + ".jpg" }

    /// Nothing is edited: the file only exists to be removed.
    public var isEmpty: Bool {
        date == nil && location == nil && rotate == 0 && !recipe.changesPixels && videoTrim == nil
    }

    /// Edits that a viewer can see (pixels, rotation, trim).
    public var changesLook: Bool { rotate != 0 || recipe.changesPixels || videoTrim != nil }
}

// MARK: - JSON

extension PhotoEdit: Codable {
    enum CodingKeys: String, CodingKey {
        case v, id, path, updated, metaVersion, date, location, rotate, render, recipe, videoTrim, originalDate, originalLocation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = try c.decodeIfPresent(Int.self, forKey: .v) ?? 1
        id = try c.decode(String.self, forKey: .id)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        updated = try c.decodeIfPresent(String.self, forKey: .updated) ?? ""
        metaVersion = try c.decodeIfPresent(Int.self, forKey: .metaVersion) ?? 0
        date = try c.decodeIfPresent(String.self, forKey: .date)
        location = try c.decodeIfPresent(PhotoEditLocation.self, forKey: .location)
        rotate = PhotoEdit.normalized(try c.decodeIfPresent(Int.self, forKey: .rotate) ?? 0)
        render = try c.decodeIfPresent(String.self, forKey: .render)
        recipe = (try? c.decodeIfPresent(PhotoEditRecipe.self, forKey: .recipe)) ?? nil ?? PhotoEditRecipe()
        videoTrim = try c.decodeIfPresent(PhotoVideoTrim.self, forKey: .videoTrim)
        if c.contains(.originalDate) {
            originalDate = .some(try c.decodeIfPresent(String.self, forKey: .originalDate))
        } else {
            originalDate = nil
        }
        if c.contains(.originalLocation) {
            originalLocation = .some(try c.decodeIfPresent(PhotoEditLocation.self, forKey: .originalLocation))
        } else {
            originalLocation = nil
        }
    }

    /// Every field of the shared format, nulls written out; `originalDate` / `originalLocation` only once set.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(id, forKey: .id)
        try c.encode(path, forKey: .path)
        try c.encode(updated, forKey: .updated)
        try c.encode(metaVersion, forKey: .metaVersion)
        if let date { try c.encode(date, forKey: .date) } else { try c.encodeNil(forKey: .date) }
        if let location { try c.encode(location, forKey: .location) } else { try c.encodeNil(forKey: .location) }
        try c.encode(rotate, forKey: .rotate)
        if let render { try c.encode(render, forKey: .render) } else { try c.encodeNil(forKey: .render) }
        try c.encode(recipe, forKey: .recipe)
        if let videoTrim { try c.encode(videoTrim, forKey: .videoTrim) } else { try c.encodeNil(forKey: .videoTrim) }
        if let originalDate {
            if let d = originalDate { try c.encode(d, forKey: .originalDate) } else { try c.encodeNil(forKey: .originalDate) }
        }
        if let originalLocation {
            if let l = originalLocation { try c.encode(l, forKey: .originalLocation) } else { try c.encodeNil(forKey: .originalLocation) }
        }
    }

    /// The bytes written to disk and to Drive (sorted keys, so an unchanged edit writes identical bytes).
    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) throws -> PhotoEdit {
        try JSONDecoder().decode(PhotoEdit.self, from: data)
    }
}

// MARK: - Changing an edit

extension PhotoEdit {
    /// 0, 90, 180 or 270 (any multiple of 90 folded in; other values round to the nearest quarter turn).
    public static func normalized(_ degrees: Int) -> Int {
        let q = Int((Double(degrees) / 90).rounded())
        return ((q % 4) + 4) % 4 * 90
    }

    /// A new, empty edit for a photo.
    public static func new(for entry: PhotoEntry) -> PhotoEdit {
        PhotoEdit(id: entry.id, path: entry.path)
    }

    /// Is `s` a local date-time `YYYY-MM-DDTHH:MM:SS` that exists on the calendar?
    public static func isValidDate(_ s: String) -> Bool {
        let a = Array(s)
        guard a.count == 19, a[4] == "-", a[7] == "-", a[10] == "T", a[13] == ":", a[16] == ":" else { return false }
        func num(_ r: Range<Int>) -> Int? {
            let part = a[r]
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(String(part))
        }
        guard let y = num(0..<4), let mo = num(5..<7), let d = num(8..<10), let h = num(11..<13), let mi = num(14..<16),
              let se = num(17..<19) else { return false }
        guard (1800...2200).contains(y), (1...12).contains(mo), (0...23).contains(h), (0...59).contains(mi), (0...59).contains(se) else {
            return false
        }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][mo - 1]
        return (1...days).contains(d)
    }

    /// The metadata as the script will see it changed: bump the version and log it.
    private mutating func metadataChanged() {
        recipe.restore = false
        metaVersion += 1
        recipe.rotations.append(PhotoEditRotationLog(v: metaVersion, r: rotate, render: render != nil))
    }

    /// The photo's date and time (as shown by the manifest entry `current`). Setting the date it had originally keeps
    /// `originalDate` (Revert still knows it). Returns whether anything changed.
    @discardableResult
    public mutating func setDate(_ newDate: String, current: PhotoEntry) -> Bool {
        guard Self.isValidDate(newDate), newDate != (date ?? current.taken) else { return false }
        if originalDate == nil { originalDate = .some(current.taken) }
        date = newDate
        metadataChanged()
        return true
    }

    /// The photo's location (`place` is its name, looked up on the phone; nil when unknown).
    @discardableResult
    public mutating func setLocation(_ loc: PhotoEditLocation, place: String?, current: PhotoEntry) -> Bool {
        guard loc.isValid else { return false }
        let now = location ?? current.gps.flatMap { $0.count >= 2 ? PhotoEditLocation(lat: $0[0], lon: $0[1]) : nil }
        guard loc != now else { return false }
        if originalLocation == nil {
            originalLocation = .some(current.gps.flatMap { $0.count >= 2 ? PhotoEditLocation(lat: $0[0], lon: $0[1]) : nil })
        }
        location = loc
        recipe.place = place
        metadataChanged()
        return true
    }

    /// Turns the photo by `degrees` clockwise (−90 = counterclockwise).
    public mutating func rotate(by degrees: Int) {
        let r = Self.normalized(rotate + degrees)
        guard r != rotate else { return }
        rotate = r
        metadataChanged()
    }

    /// Sets the pixel recipe (and the rotation the editor ended on); the render name follows. A change of rotation or
    /// of whether there is a render bumps the metadata version.
    public mutating func setLook(_ newRecipe: PhotoEditRecipe, rotate newRotate: Int) {
        var r = newRecipe
        r.place = recipe.place
        r.rotations = recipe.rotations
        recipe = r
        let wantRender = r.changesPixels ? renderName : nil
        let turn = Self.normalized(newRotate)
        if turn != rotate || wantRender != render {
            rotate = turn
            render = wantRender
            metadataChanged()
        }
    }

    public mutating func setTrim(_ trim: PhotoVideoTrim?) {
        recipe.restore = false
        guard let trim else { videoTrim = nil; return }
        videoTrim = trim.end > trim.start ? trim : nil
    }

    /// The rotation the original file on Drive carries once the script applied version `applied` (manifest
    /// `edit.metaVersion`; 0 = nothing applied): the script rebuilds the file from its untouched copy with that
    /// version's state, rotating it only when that version had no render.
    public func baseRotation(applied: Int) -> Int {
        guard applied > 0, let state = recipe.rotations.last(where: { $0.v <= applied }), !state.render else { return 0 }
        return state.r
    }

    /// The edit as the app shows it: which metadata still has to be overlaid on the manifest entry.
    public func isApplied(_ manifest: PhotoManifestEdit?) -> Bool {
        (manifest?.metaVersion ?? 0) >= metaVersion
    }
}

// MARK: - Revert

/// What Revert to Original does on the phone. Both trash `<id>.json` and `<id>.jpg` on Drive (the script restores its
/// untouched copy of the original when the json is gone).
public enum PhotoEditRevert: Sendable, Equatable {
    /// The script never applied the edit: the local edit just goes.
    case remove
    /// The manifest still shows the applied edit until the script's next run: a local-only marker (never uploaded)
    /// overlays the original values meanwhile, removed once the manifest drops the photo's `edit`.
    case restore(PhotoEdit)
}

extension PhotoEdit {
    /// The local marker Revert leaves while the manifest still shows the applied edit.
    public var isRestore: Bool { recipe.restore }

    /// Revert to Original, given the photo's manifest `edit`: a local restore marker while the manifest shows an
    /// edit, else plain removal.
    public func revert(applied manifest: PhotoManifestEdit?, now: String) -> PhotoEditRevert {
        guard manifest != nil else { return .remove }
        var r = PhotoEdit(id: id, path: path, updated: now, metaVersion: metaVersion, date: originalDate ?? nil,
                          location: originalLocation ?? nil, rotate: 0, render: nil,
                          recipe: PhotoEditRecipe(rotations: recipe.rotations), videoTrim: nil,
                          originalDate: originalDate, originalLocation: originalLocation)
        r.metadataChanged()
        r.recipe.restore = true
        return .restore(r)
    }

    /// The manifest entry as the app shows it: date, location and place overlaid until the script applied them; width
    /// and height turned by the rotation the thumbnail and original do not carry yet, and cropped when there is a
    /// render (manifest `w`/`h` describe the original file).
    public func overlay(_ entry: PhotoEntry) -> PhotoEntry {
        var e = entry
        if !isApplied(entry.edit) {
            if let date { e.taken = date } else if let o = originalDate { e.taken = o }
            if let location {
                e.gps = [location.lat, location.lon]
                e.place = recipe.place
            } else if let o = originalLocation {
                e.gps = o.map { [$0.lat, $0.lon] }
                if o == nil { e.place = nil }
            }
        }
        if Self.normalized(rotate - baseRotation(applied: entry.edit?.metaVersion ?? 0)) % 180 == 90 { swap(&e.w, &e.h) }
        if render != nil, let crop = recipe.crop, !crop.isFull, let w = e.w, let h = e.h {
            e.w = max(1, Int((Double(w) * crop.w).rounded()))
            e.h = max(1, Int((Double(h) * crop.h).rounded()))
        }
        return e
    }

    /// The clockwise turn the app adds to the original (and its thumbnail) on Drive as they are now.
    public func pendingTurn(_ manifest: PhotoManifestEdit?) -> Int {
        Self.normalized(rotate - baseRotation(applied: manifest?.metaVersion ?? 0))
    }
}

// MARK: - The manifest as the phone shows it

extension PhotoManifest {
    /// The manifest with the phone's edits overlaid (`PhotoEdit.overlay`): a photo whose date changed moves to its new
    /// place (newest first, undated last), the others keep their order. `order[i]` is the index in `self.photos` of
    /// photo i of the result (nil when the order did not change).
    public func overlaying(_ edits: [String: PhotoEdit]) -> (manifest: PhotoManifest, order: [Int]?) {
        guard !edits.isEmpty else { return (self, nil) }
        var out = self
        var moved: [Int] = []
        for (i, p) in photos.enumerated() {
            guard let e = edits[p.id] else { continue }
            let o = e.overlay(p)
            if o.taken != p.taken { moved.append(i) }
            out.photos[i] = o
        }
        guard !moved.isEmpty else { return (out, nil) }
        let movedSet = Set(moved)
        var order = photos.indices.filter { !movedSet.contains($0) }
        for i in moved.sorted(by: { Self.newer(out.photos[$0], than: out.photos[$1]) }) {
            let p = out.photos[i]
            if p.taken == nil {
                order.append(i)
            } else {
                let at = order.firstIndex { j in out.photos[j].taken.map { $0 < p.taken! } ?? true } ?? order.count
                order.insert(i, at: at)
            }
        }
        out.photos = order.map { out.photos[$0] }
        return (out, order)
    }

    private static func newer(_ a: PhotoEntry, than b: PhotoEntry) -> Bool {
        switch (a.taken, b.taken) {
        case let (x?, y?): return x > y
        case (_?, nil): return true
        default: return false
        }
    }

    /// Embedding rows reordered like `overlaying` reordered the photos.
    public static func vectors(_ vectors: [Float]?, order: [Int]?, dim: Int) -> [Float]? {
        guard let vectors, let order else { return vectors }
        guard vectors.count >= order.count * dim else { return nil }
        var out: [Float] = []
        out.reserveCapacity(order.count * dim)
        for i in order { out.append(contentsOf: vectors[(i * dim)..<((i + 1) * dim)]) }
        return out
    }
}
