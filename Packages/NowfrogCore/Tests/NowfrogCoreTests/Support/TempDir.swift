import Foundation
import XCTest

/// A fresh temporary directory, removed when the test ends.
func makeTempDir(_ test: XCTestCase, file: StaticString = #filePath) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("nowfrog-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

func fileExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
