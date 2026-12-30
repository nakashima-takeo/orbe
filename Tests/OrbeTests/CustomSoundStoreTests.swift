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

  func testRestoredSoundsWithSanitizedNamesSurviveRemovalOfAnotherWorkspace() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    for file in ["global.wav", "workspace.wav", "removed.wav"] { try place(file) }
    let settings = #"""
      {"version":1,"values":{"notification-sound-custom-done":
        {"file":"global.wav","name":"bell\t\nclip.wav","duration":"0.100"}}}
      """#
    let workspaces = #"""
      {"version":\#(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[
        {"name":"main","rootPath":"/","activeTab":0,"tabs":[],"settingsOverride":{
          "notification-sound-custom-done":{"file":"workspace.wav","name":"  ","duration":"1"}}},
        {"name":"other","rootPath":"/","activeTab":0,"tabs":[],"settingsOverride":{
          "notification-sound-custom-waiting":{"file":"removed.wav","duration":"2"}}}]}
      """#
    try Data(settings.utf8).write(to: settingsFile())
    try Data(workspaces.utf8).write(to: workspacesFile())

    let controller = WindowController()
    let other = try XCTUnwrap(controller.workspaces.first { $0.name == "other" })
    _ = try controller.session.controlRemoveWorkspace(workspaceId: other.id).get()

    XCTAssertEqual(try names(), ["global.wav", "workspace.wav"])
    let key = SettingKeys.notificationSoundCustomDone
    XCTAssertEqual(
      controller.settingsStore.global[key],
      CustomSoundSource(file: "global.wav", name: "bell clip.wav", duration: 0.1))
    XCTAssertEqual(
      controller.current.settingsOverride?[key],
      CustomSoundSource(file: "workspace.wav", name: "workspace.wav", duration: 1))
  }
}
