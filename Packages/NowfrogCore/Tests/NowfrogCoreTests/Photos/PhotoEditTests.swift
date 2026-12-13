import Foundation
import XCTest
@testable import NowfrogCore

/// Non-destructive edits: the shared edit file format, metadata versions, the overlay until the PC script applied
/// them, and Revert.
final class PhotoEditTests: XCTestCase {
    private let entry = PhotoEntry(id: "abc123", path: "2019/2019-08-14_183205.jpg", taken: "2019-08-14T18:32:05", kind: "photo",
                                   w: 4000, h: 3000, place: "Taormina, IT", gps: [37.85, 15.28])

    private func object(_ e: PhotoEdit) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: e.encoded(), options: [.fragmentsAllowed]) as! [String: Any]
    }

    // MARK: File format

    func testNewEditWritesEveryFieldOfTheSharedFormatWithNulls() throws {
        let e = PhotoEdit.new(for: entry)
        let o = try object(e)
        XCTAssertEqual(Set(o.keys), ["v", "id", "path", "updated", "metaVersion", "date", "location", "rotate", "render", "recipe", "videoTrim"])
        XCTAssertEqual(o["v"] as? Int, 1)
        XCTAssertEqual(o["id"] as? String, "abc123")
        XCTAssertEqual(o["path"] as? String, "2019/2019-08-14_183205.jpg")
        XCTAssertEqual(o["metaVersion"] as? Int, 0)
        XCTAssertTrue(o["date"] is NSNull)
        XCTAssertTrue(o["location"] is NSNull)
        XCTAssertEqual(o["rotate"] as? Int, 0)
        XCTAssertTrue(o["render"] is NSNull)
        XCTAssertTrue(o["videoTrim"] is NSNull)
        XCTAssertEqual((o["recipe"] as? [String: Any])?.count, 0, "an empty recipe is {}")
        XCTAssertTrue(String(data: try e.encoded(), encoding: .utf8)!.contains(#""path":"2019/2019-08-14_183205.jpg""#), "slashes are not escaped")
    }

    func testRoundTripKeepsEverythingIncludingOriginalNulls() throws {
        let undated = PhotoEntry(id: "u1", path: "Senza data/IMG_1.png", taken: nil, kind: "photo")
        var e = PhotoEdit.new(for: undated)
        e.updated = "2026-12-13T10:00:00Z"
        XCTAssertTrue(e.setDate("2001-02-03T04:05:06", current: undated))
        XCTAssertTrue(e.setLocation(PhotoEditLocation(lat: 45.5, lon: 9.25), place: "Milan, IT", current: undated))
        e.rotate(by: 90)
        var r = PhotoEditRecipe(crop: PhotoEditRect(x: 0.1, y: 0.2, w: 0.5, h: 0.6), auto: true, filter: .noir, filterAmount: 0.5)
        r.set(.exposure, 0.3)
        r.markup = PhotoMarkup(drawing: "AAAA", canvasW: 300, canvasH: 200, texts: [PhotoMarkupText(id: "t", text: "Hi", x: 0.5, y: 0.5)])
        e.setLook(r, rotate: 90)
        e.setTrim(nil)
        let o = try object(e)
        XCTAssertEqual(o["date"] as? String, "2001-02-03T04:05:06")
        XCTAssertTrue(o["originalDate"] is NSNull, "the original had no date: an explicit null")
        XCTAssertTrue(o["originalLocation"] is NSNull)
        XCTAssertEqual(o["location"] as? [String: Double], ["lat": 45.5, "lon": 9.25])
        XCTAssertEqual(o["render"] as? String, "u1.jpg")
        XCTAssertEqual(o["rotate"] as? Int, 90)
        let back = try PhotoEdit.decode(e.encoded())
        XCTAssertEqual(back, e)
        XCTAssertEqual(back.originalDate, .some(nil))
        XCTAssertEqual(back.recipe.value(.exposure), 0.3, accuracy: 1e-9)
        XCTAssertEqual(back.recipe.place, "Milan, IT")
    }

    func testOriginalsAbsentUntilFirstChange() throws {
        var e = PhotoEdit.new(for: entry)
        e.rotate(by: 90)
        let o = try object(e)
        XCTAssertNil(o["originalDate"])
        XCTAssertNil(o["originalLocation"])
        XCTAssertTrue(e.setDate("2019-08-15T09:00:00", current: entry))
        XCTAssertEqual(try object(e)["originalDate"] as? String, "2019-08-14T18:32:05")
        XCTAssertTrue(e.setDate("2019-08-16T09:00:00", current: entry))
        XCTAssertEqual(e.originalDate, .some("2019-08-14T18:32:05"), "kept from the first change")
        XCTAssertTrue(e.setLocation(PhotoEditLocation(lat: 1, lon: 2), place: nil, current: entry))
        XCTAssertEqual(e.originalLocation, .some(PhotoEditLocation(lat: 37.85, lon: 15.28)))
    }

    func testDecodesAScriptWrittenFileAndIgnoresUnknownRecipeKeys() throws {
        let json = #"{"v":1,"id":"x","path":"2020/a.jpg","updated":"2026-01-01T00:00:00Z","metaVersion":3,"date":null,"location":null,"rotate":-90,"render":null,"recipe":{"future":1,"adjust":{"exposure":0.2,"bogus":1}},"videoTrim":{"start":1.5,"end":4}}"#
        let e = try PhotoEdit.decode(Data(json.utf8))
        XCTAssertEqual(e.rotate, 270)
        XCTAssertEqual(e.metaVersion, 3)
        XCTAssertEqual(e.recipe.adjust, ["exposure": 0.2])
        XCTAssertEqual(e.videoTrim, PhotoVideoTrim(start: 1.5, end: 4))
        XCTAssertNil(e.originalDate)
    }

    func testManifestEntryDecodesTheScriptsEditField() throws {
        let m = try PhotoManifest.decode(Data(#"{"photos":[{"id":"a","path":"2020/a.jpg","kind":"photo","edit":{"metaVersion":2,"render":"a.jpg"}},{"id":"b","path":"2020/b.jpg"}]}"#.utf8))
        XCTAssertEqual(m.photos[0].edit, PhotoManifestEdit(metaVersion: 2, render: "a.jpg"))
        XCTAssertNil(m.photos[1].edit)
        let again = try PhotoManifest.decode(JSONEncoder().encode(m))
        XCTAssertEqual(again.photos[0].edit, m.photos[0].edit)
    }

    // MARK: Validation

    func testDateValidation() {
        XCTAssertTrue(PhotoEdit.isValidDate("2024-02-29T23:59:59"))
        XCTAssertFalse(PhotoEdit.isValidDate("2023-02-29T10:00:00"))
        XCTAssertFalse(PhotoEdit.isValidDate("2023-13-01T10:00:00"))
        XCTAssertFalse(PhotoEdit.isValidDate("2023-01-01 10:00:00"))
        XCTAssertFalse(PhotoEdit.isValidDate("2023-01-01T24:00:00"))
        XCTAssertFalse(PhotoEdit.isValidDate("2023-01-01"))
        var e = PhotoEdit.new(for: entry)
        XCTAssertFalse(e.setDate("nope", current: entry))
        XCTAssertFalse(e.setDate("2019-08-14T18:32:05", current: entry), "the same date is no change")
        XCTAssertEqual(e.metaVersion, 0)
        XCTAssertFalse(e.setLocation(PhotoEditLocation(lat: 91, lon: 0), place: nil, current: entry))
        XCTAssertFalse(e.setLocation(PhotoEditLocation(lat: 37.85, lon: 15.28), place: nil, current: entry), "same place")
    }

    func testSafeIDs() {
        XCTAssertTrue(PhotoEdit.isSafeID("a1B2_c-3"))
        XCTAssertFalse(PhotoEdit.isSafeID(""))
        XCTAssertFalse(PhotoEdit.isSafeID("../x"))
        XCTAssertFalse(PhotoEdit.isSafeID("a/b"))
        XCTAssertFalse(PhotoEdit.isSafeID("a.json"))
        XCTAssertFalse(PhotoEdit.isSafeID(String(repeating: "a", count: 129)))
    }

    // MARK: Metadata versions

    func testEveryMetadataChangeBumpsTheVersionAndPixelOnlyChangesDoNot() {
        var e = PhotoEdit.new(for: entry)
        e.rotate(by: 90)
        XCTAssertEqual(e.metaVersion, 1)
        e.rotate(by: -90)
        XCTAssertEqual(e.rotate, 0)
        XCTAssertEqual(e.metaVersion, 2)
        e.rotate(by: 360)
        XCTAssertEqual(e.metaVersion, 2, "a full turn is no change")
        var r = PhotoEditRecipe()
        r.set(.contrast, 0.4)
        e.setLook(r, rotate: 0)
        XCTAssertEqual(e.render, "abc123.jpg")
        XCTAssertEqual(e.metaVersion, 3, "a render appearing bumps (the script stops rotating the original)")
        r.set(.contrast, 0.5)
        e.setLook(r, rotate: 0)
        XCTAssertEqual(e.metaVersion, 3, "changing pixels of an existing render does not")
        e.setLook(PhotoEditRecipe(), rotate: 0)
        XCTAssertNil(e.render)
        XCTAssertEqual(e.metaVersion, 4)
        e.setTrim(PhotoVideoTrim(start: 1, end: 2))
        XCTAssertEqual(e.metaVersion, 4, "trim is not metadata")
        XCTAssertEqual(e.recipe.rotations.map(\.v), [1, 2, 3, 4])
    }

    func testSetLookKeepsThePlaceAndTheLog() {
        var e = PhotoEdit.new(for: entry)
        e.setLocation(PhotoEditLocation(lat: 1, lon: 2), place: "Somewhere, IT", current: entry)
        var r = PhotoEditRecipe()
        r.flipH = true
        e.setLook(r, rotate: 180)
        XCTAssertEqual(e.recipe.place, "Somewhere, IT")
        XCTAssertEqual(e.recipe.rotations.count, 2)
        XCTAssertTrue(e.recipe.flipH)
        XCTAssertEqual(e.rotate, 180)
    }

    func testRecipeNeedsARenderOnlyForPixelEdits() {
        var r = PhotoEditRecipe()
        XCTAssertFalse(r.changesPixels)
        r.crop = .full
        XCTAssertFalse(r.changesPixels, "a full-frame crop is no crop")
        r.set(.vignette, 0.0001)
        XCTAssertFalse(r.changesPixels)
        r.set(.sharpness, -1)
        XCTAssertFalse(r.changesPixels, "one-sided sliders clamp at 0")
        r.filter = .mono
        XCTAssertTrue(r.changesPixels)
        r.filter = nil
        r.markup = PhotoMarkup(texts: [PhotoMarkupText(text: "  ", x: 0, y: 0)])
        XCTAssertFalse(r.changesPixels, "blank text is nothing")
        r.straighten = 2
        XCTAssertTrue(r.changesPixels)
    }

    // MARK: Rotation the original carries

    func testBaseRotationIsTheAppliedStatesRotationWhenItHadNoRender() {
        var e = PhotoEdit.new(for: entry)
        e.rotate(by: 90)                                    // v1: 90, no render
        var r = PhotoEditRecipe()
        r.set(.exposure, 0.2)
        e.setLook(r, rotate: 90)                            // v2: 90, render
        e.setLook(r, rotate: 180)                           // v3: 180, render
        e.setLook(PhotoEditRecipe(), rotate: 180)           // v4: 180, no render
        XCTAssertEqual(e.baseRotation(applied: 0), 0)
        XCTAssertEqual(e.baseRotation(applied: 1), 90)
        XCTAssertEqual(e.baseRotation(applied: 2), 0, "with a render the script rebuilds the original unrotated")
        XCTAssertEqual(e.baseRotation(applied: 3), 0)
        XCTAssertEqual(e.baseRotation(applied: 4), 180)
        XCTAssertEqual(e.baseRotation(applied: 9), 180)
        XCTAssertEqual(e.pendingTurn(PhotoManifestEdit(metaVersion: 1)), 90)
        XCTAssertEqual(e.pendingTurn(PhotoManifestEdit(metaVersion: 4)), 0)
    }

    // MARK: Overlay until the script applied it

    func testOverlayShowsTheEditUntilTheManifestCatchesUp() {
        var e = PhotoEdit.new(for: entry)
        e.setDate("2020-01-02T03:04:05", current: entry)
        e.setLocation(PhotoEditLocation(lat: 45, lon: 9), place: "Milan, IT", current: entry)
        e.rotate(by: 90)
        let shown = e.overlay(entry)
        XCTAssertEqual(shown.taken, "2020-01-02T03:04:05")
        XCTAssertEqual(shown.gps, [45, 9])
        XCTAssertEqual(shown.place, "Milan, IT")
        XCTAssertEqual(shown.w, 3000)
        XCTAssertEqual(shown.h, 4000)

        // The script applied it: the manifest entry already carries date, place and the rotated size.
        var applied = entry
        applied.taken = "2020-01-02T03:04:05"
        applied.place = "Milano, IT"
        applied.w = 3000
        applied.h = 4000
        applied.edit = PhotoManifestEdit(metaVersion: e.metaVersion)
        let after = e.overlay(applied)
        XCTAssertEqual(after.place, "Milano, IT", "the manifest wins once applied")
        XCTAssertEqual(after.w, 3000, "the rotation is not applied twice")
        XCTAssertEqual(after.h, 4000)

        // An older version applied: the newer date still overlays.
        var older = entry
        older.edit = PhotoManifestEdit(metaVersion: 1)
        XCTAssertEqual(e.overlay(older).taken, "2020-01-02T03:04:05")
    }

    func testOverlayCropsTheSizeWhenThereIsARender() {
        var e = PhotoEdit.new(for: entry)
        e.setLook(PhotoEditRecipe(crop: PhotoEditRect(x: 0, y: 0, w: 0.5, h: 0.5)), rotate: 90)
        let shown = e.overlay(entry)
        XCTAssertEqual(shown.w, 1500)
        XCTAssertEqual(shown.h, 2000)
    }

    func testManifestOverlayMovesRedatedPhotosAndKeepsVectorsInStep() {
        let m = PhotoManifest(photos: [
            PhotoEntry(id: "a", path: "2024/a.jpg", taken: "2024-01-01T00:00:00", kind: "photo"),
            PhotoEntry(id: "b", path: "2023/b.jpg", taken: "2023-01-01T00:00:00", kind: "photo"),
            PhotoEntry(id: "c", path: "2022/c.jpg", taken: "2022-01-01T00:00:00", kind: "photo"),
            PhotoEntry(id: "d", path: "Senza data/d.jpg", taken: nil, kind: "photo"),
        ])
        var ea = PhotoEdit.new(for: m.photos[0])
        ea.setDate("2022-06-01T00:00:00", current: m.photos[0])
        var ed = PhotoEdit.new(for: m.photos[3])
        ed.setDate("2025-01-01T00:00:00", current: m.photos[3])
        var eb = PhotoEdit.new(for: m.photos[1])
        eb.rotate(by: 90)
        let (out, order) = m.overlaying(["a": ea, "d": ed, "b": eb])
        XCTAssertEqual(out.photos.map(\.id), ["d", "b", "a", "c"])
        XCTAssertEqual(order, [3, 1, 0, 2])
        let vectors: [Float] = [0, 0, 1, 1, 2, 2, 3, 3]
        XCTAssertEqual(PhotoManifest.vectors(vectors, order: order, dim: 2), [3, 3, 1, 1, 0, 0, 2, 2])
        XCTAssertEqual(PhotoManifest.vectors(vectors, order: nil, dim: 2), vectors)

        let (same, none) = m.overlaying(["b": eb])
        XCTAssertNil(none, "no date changed: the order stays")
        XCTAssertEqual(same.photos.map(\.id), ["a", "b", "c", "d"])
        XCTAssertNil(m.overlaying([:]).order)
    }

    func testUndatingMovesToTheEnd() {
        let m = PhotoManifest(photos: [
            PhotoEntry(id: "a", path: "Senza data/a.jpg", taken: nil, kind: "photo"),
            PhotoEntry(id: "b", path: "2023/b.jpg", taken: "2023-01-01T00:00:00", kind: "photo"),
        ])
        // A restore file for a photo that had no date (the script had moved it to a year folder).
        var applied = m.photos[1]
        applied.edit = PhotoManifestEdit(metaVersion: 1)
        var e = PhotoEdit(id: "b", path: "2023/b.jpg", metaVersion: 2, date: nil, originalDate: .some(nil))
        e.recipe.restore = true
        let (out, _) = PhotoManifest(photos: [m.photos[0], applied]).overlaying(["b": e])
        XCTAssertEqual(out.photos.map(\.id), ["a", "b"])
        XCTAssertNil(out.photos[1].taken)
    }

    // MARK: Revert

    func testRevertBeforeTheScriptRanRemovesEverything() {
        var e = PhotoEdit.new(for: entry)
        e.setDate("2020-01-02T03:04:05", current: entry)
        e.rotate(by: 90)
        XCTAssertEqual(e.revert(applied: nil, now: "t"), .remove)
    }

    func testRevertAfterAnAppliedRenderLeavesALocalMarker() {
        var e = PhotoEdit.new(for: entry)
        e.setLook(PhotoEditRecipe(auto: true), rotate: 0)
        guard case .restore(let r) = e.revert(applied: PhotoManifestEdit(metaVersion: 1, render: "abc123.jpg"), now: "t") else {
            return XCTFail("the manifest shows the render until the script restores: a local marker meanwhile")
        }
        XCTAssertNil(r.render)
        XCTAssertNil(r.date, "the date was never changed: shown as the manifest has it")
        XCTAssertEqual(e.revert(applied: nil, now: "t"), .remove)
    }

    func testRevertAfterTheScriptChangedTheOriginalWritesTheOriginalsBack() throws {
        var e = PhotoEdit.new(for: entry)
        e.setDate("2020-01-02T03:04:05", current: entry)
        e.setLocation(PhotoEditLocation(lat: 45, lon: 9), place: "Milan, IT", current: entry)
        e.rotate(by: 270)
        e.setLook(PhotoEditRecipe(auto: true), rotate: 270)
        e.setTrim(nil)
        guard case .restore(let r) = e.revert(applied: PhotoManifestEdit(metaVersion: 3), now: "2026-12-13T10:00:00Z") else {
            return XCTFail("expected a restore file")
        }
        XCTAssertEqual(r.metaVersion, e.metaVersion + 1)
        XCTAssertEqual(r.date, "2019-08-14T18:32:05")
        XCTAssertEqual(r.location, PhotoEditLocation(lat: 37.85, lon: 15.28))
        XCTAssertEqual(r.rotate, 0)
        XCTAssertNil(r.render)
        XCTAssertNil(r.videoTrim)
        XCTAssertFalse(r.recipe.changesPixels)
        XCTAssertTrue(r.isRestore)
        XCTAssertEqual(r.updated, "2026-12-13T10:00:00Z")
        XCTAssertEqual(r.originalDate, e.originalDate)
        XCTAssertEqual(r.baseRotation(applied: r.metaVersion), 0)
        let o = try object(r)
        XCTAssertEqual(o["originalDate"] as? String, "2019-08-14T18:32:05")
        XCTAssertEqual(o["date"] as? String, "2019-08-14T18:32:05")
        // Until applied, the app shows the original values (the manifest still shows the edited ones).
        var shown = entry
        shown.taken = "2020-01-02T03:04:05"
        shown.w = 3000
        shown.h = 4000
        shown.edit = PhotoManifestEdit(metaVersion: 3)
        let o2 = r.overlay(shown)
        XCTAssertEqual(o2.taken, "2019-08-14T18:32:05")
        XCTAssertEqual(o2.w, 4000, "turned back by the rotation the original carries")
        // Editing again makes it an ordinary edit.
        var again = r
        again.rotate(by: 90)
        XCTAssertFalse(again.isRestore)
    }
}
