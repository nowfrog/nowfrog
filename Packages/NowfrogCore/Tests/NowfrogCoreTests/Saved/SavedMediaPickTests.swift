import XCTest
@testable import NowfrogCore

final class SavedMediaPickTests: XCTestCase {
    private func carousel() -> SavedItem {
        var item = SavedItem(id: "20251210-100000-a1b2", url: "https://www.instagram.com/p/abc/", kind: .instagram,
                             title: "Post", savedAt: Date(timeIntervalSince1970: 1_765_360_800))
        item.files = [
            SavedFile(path: "reader.html", role: .reader, mime: "text/html", bytes: 10),
            SavedFile(path: "thumb.jpg", role: .thumbnail, mime: "image/jpeg", bytes: 10),
            SavedFile(path: "media/1.jpg", role: .image, mime: "image/jpeg", bytes: 10),
            SavedFile(path: "media/2.mp4", role: .video, mime: "video/mp4", bytes: 10),
            SavedFile(path: "media/3.jpg", role: .image, mime: "image/jpeg", bytes: 10),
            SavedFile(path: "captions.vtt", role: .caption, mime: "text/vtt", bytes: 10),
        ]
        return item
    }

    func testEligibleFilesPerTargetKeepTheItemOrder() {
        let item = carousel()
        XCTAssertEqual(SavedMediaPick.eligible(item, for: .exploreIT).map(\.path), ["media/1.jpg", "media/3.jpg"])
        XCTAssertEqual(SavedMediaPick.eligible(item, for: .smileAI).map(\.path), ["media/1.jpg", "media/2.mp4", "media/3.jpg"])
        XCTAssertEqual(SavedMediaPick.eligible(item, for: .photos).map(\.path), ["media/1.jpg", "media/2.mp4", "media/3.jpg"])
    }

    func testPickerOnlyWithMoreThanOneEligibleFile() {
        var item = carousel()
        XCTAssertTrue(SavedMediaPick.needsPicker(item, for: .smileAI))
        XCTAssertTrue(SavedMediaPick.needsPicker(item, for: .exploreIT))
        item.files.removeAll { $0.path == "media/3.jpg" }
        XCTAssertFalse(SavedMediaPick.needsPicker(item, for: .exploreIT), "one photo goes directly")
        XCTAssertTrue(SavedMediaPick.needsPicker(item, for: .smileAI), "a photo and a video")
        item.files.removeAll { $0.role == .image }
        XCTAssertFalse(SavedMediaPick.needsPicker(item, for: .exploreIT))
        XCTAssertTrue(SavedMediaPick.eligible(item, for: .exploreIT).isEmpty)
        XCTAssertFalse(SavedMediaPick.needsPicker(item, for: .photos))
    }

    func testSelectionIsSentInTheItemOrder() {
        let files = SavedMediaPick.eligible(carousel(), for: .smileAI)
        var selected: Set<String> = []
        selected = SavedMediaPick.toggled(selected, "media/3.jpg")
        selected = SavedMediaPick.toggled(selected, "media/1.jpg")
        XCTAssertEqual(SavedMediaPick.ordered(selected, in: files).map(\.path), ["media/1.jpg", "media/3.jpg"])
        selected = SavedMediaPick.toggled(selected, "media/3.jpg")
        XCTAssertEqual(SavedMediaPick.ordered(selected, in: files).map(\.path), ["media/1.jpg"])
        XCTAssertEqual(SavedMediaPick.ordered(["gone.jpg"], in: files), [])
    }

    func testSelectAllThenDeselectAll() {
        let files = SavedMediaPick.eligible(carousel(), for: .photos)
        let all = SavedMediaPick.toggledAll(["media/2.mp4"], in: files)
        XCTAssertEqual(all, ["media/1.jpg", "media/2.mp4", "media/3.jpg"])
        XCTAssertTrue(SavedMediaPick.allSelected(all, in: files))
        XCTAssertEqual(SavedMediaPick.toggledAll(all, in: files), [])
        XCTAssertFalse(SavedMediaPick.allSelected([], in: []))
    }

    func testCounterTitle() {
        XCTAssertEqual(SavedMediaPick.counter(selected: 2, of: 7), "2 of 7 selected")
        XCTAssertEqual(SavedMediaPick.counter(selected: 0, of: 3), "0 of 3 selected")
    }

    func testSmileChoiceOnlyWhenAVideoGoesToSmileAI() {
        let files = SavedMediaPick.eligible(carousel(), for: .smileAI)
        let photos = files.filter { $0.role == .image }
        XCTAssertTrue(SavedMediaPick.needsSmileChoice(files, for: .smileAI))
        XCTAssertFalse(SavedMediaPick.needsSmileChoice(photos, for: .smileAI))
        XCTAssertFalse(SavedMediaPick.needsSmileChoice(files, for: .photos))
        XCTAssertFalse(SavedMediaPick.needsSmileChoice([], for: .smileAI))
    }

    func testTargetsMapToShareDestinations() {
        XCTAssertEqual(SavedMediaTarget.exploreIT.shareDestination, .exploreIT)
        XCTAssertEqual(SavedMediaTarget.smileAI.shareDestination, .smileAI)
        XCTAssertNil(SavedMediaTarget.photos.shareDestination)
        XCTAssertEqual(SavedMediaTarget.photos.confirmTitle, "Save")
        XCTAssertEqual(SavedMediaTarget.smileAI.confirmTitle, "Upload")
    }

    func testDurationText() {
        XCTAssertEqual(SavedMediaPick.durationText(7.4), "0:07")
        XCTAssertEqual(SavedMediaPick.durationText(725), "12:05")
        XCTAssertEqual(SavedMediaPick.durationText(3723), "1:02:03")
        XCTAssertEqual(SavedMediaPick.durationText(.nan), "0:00")
        XCTAssertEqual(SavedMediaPick.durationText(-3), "0:00")
    }
}
