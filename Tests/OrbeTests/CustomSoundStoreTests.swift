import OrbeTestSupport
import XCTest

@testable import Orbe

final class CustomSoundStoreTests: OrbeTestCase {

  @discardableResult
  private func place(_ name: String) throws -> URL {
    let url = try XCTUnwrap(CustomSoundStore.url(for: name))
    try Data("wav".utf8).write(to: url)
    return url
  }

  private func names() throws -> Set<String> {
    let dir = try XCTUnwrap(CustomSoundStore.directoryURL())
    let files = try FileManager.default.contentsOfDirectory(
      at: dir, includingPropertiesForKeys: nil)
    return Set(files.map(\.lastPathComponent))
  }

  func testDirectoryIsIsolated() throws {
    let dir = try XCTUnwrap(CustomSoundStore.directoryURL())
    XCTAssertEqual(dir.lastPathComponent, "sounds")
    XCTAssertEqual(
      dir.deletingLastPathComponent().path, TestScratch.caseDir.path,
      "置き場が per-test ディレクトリの外にある: \(dir.path)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path), "参照時に作られる")
  }

  func testUrlRejectsInvalidFileNames() {
    for bad in ["", "  ", ".", "..", "../evil.wav", "sub/evil.wav", "/\u{301}a", "a\n.wav", "a\0"] {
      XCTAssertNil(CustomSoundStore.url(for: bad), bad)
    }
  }

  func testCollectGarbageRemovesOnlyUnreferencedFiles() throws {
    try place("kept.wav")
    try place("orphan.wav")
    CustomSoundStore.collectGarbage(referenced: ["kept.wav"])
    XCTAssertEqual(try names(), ["kept.wav"])
    CustomSoundStore.collectGarbage(referenced: [])
    XCTAssertTrue(try names().isEmpty, "参照が無ければ全部消える")
  }
}
