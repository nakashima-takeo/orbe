import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest
import os

@testable import Orbe

@MainActor
final class HarnessFileReferenceStoreTests: OrbeTestCase {
  private func key(
    _ path: String, cwd: String = "/w/sub", worktreeRoot: String = "/w"
  ) -> HarnessFileReferenceKey {
    HarnessFileReferenceKey(
      path: path, scope: HarnessFileReferenceScope(cwd: cwd, worktreeRoot: worktreeRoot))
  }

  func testResolvesToFirstExistingAbsolutePath() async {
    let home = NSHomeDirectory() + "/home.swift"
    let files = FakeFiles([
      "/w/sub/both.swift", "/w/both.swift", "/w/root.swift", "/x/a.swift", home, "a.swift",
      "/w/sub/docs/", "/w/sub/docs/../both.swift",
    ])
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    let cases: [(HarnessFileReferenceKey, String?)] = [
      (key("both.swift"), "/w/sub/both.swift"),
      (key("root.swift"), "/w/root.swift"),
      (key("/x/a.swift"), "/x/a.swift"),
      (key("~/home.swift"), home),
      (key("gone.swift"), nil),
      (key("docs/"), "/w/sub/docs"),
      (key("docs/../both.swift"), "/w/sub/both.swift"),
      (key("gone/../both.swift"), nil),
      (key("both.swift/"), nil),
      (key("a.swift", cwd: "", worktreeRoot: ""), nil),
    ]
    for (key, expected) in cases {
      let resolution = await store.resolve(key)
      XCTAssertEqual(resolution.path, expected, key.path)
      XCTAssertEqual(store.latest(key), resolution, "確認済みの結果は待たずに読める: \(key.path)")
    }
  }

  func testConcurrentChecksJoinAndReleasedResultIsNotStored() async {
    let files = FakeFiles(["/w/sub/a.swift"], blocks: true)
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    let first = Task { await store.resolve(self.key("a.swift")) }
    let second = Task { await store.resolve(self.key("a.swift")) }
    while files.probed.isEmpty { await Task.yield() }
    store.invalidate()
    for _ in 0..<2 { files.gate.signal() }
    let results = await [first.value, second.value]
    XCTAssertEqual(results.map(\.path), ["/w/sub/a.swift", "/w/sub/a.swift"])
    XCTAssertEqual(files.probed, ["/w/sub/a.swift"], "確認は 1 回に合流する")
    XCTAssertNil(store.latest(key("a.swift")))
  }

  func testMissingWorkingFolderHasNoWorktreeRoot() throws {
    let repo = try TempGitRepo()
    let folder = repo.dir.appendingPathComponent(".worktrees/gone", isDirectory: true)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: folder.path,
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": []])
    model.refreshWorkingLocation()
    XCTAssertEqual(model.fileReferenceScope.worktreeRoot, "")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    model.refreshWorkingLocation()
    XCTAssertEqual(model.fileReferenceScope.worktreeRoot, repo.root)
  }

  func testOpenButtonFollowsRechecksInConversation() throws {
    enableSwiftUIAccessibility()
    let files = FakeFiles(["/w/a.swift"])
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/w",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: [
        "s1": [DesignSceneFixtures.harnessReadTool("r", title: "Read a.swift", output: "x")]
      ],
      fileReferenceStore: HarnessFileReferenceStore(fileExists: { files.exists($0) }))
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
        backing: .buffered, defer: false))
    func mount() {
      window.contentView = NSHostingView(
        rootView: HarnessTabScreenView(model: model)
          .environment(\.localization, LocalizationStore(language: .ja))
          .environment(\.chromeFontResolver, ChromeFontResolver()))
      flush(window)
    }
    func showsOpenButton() throws -> Bool {
      try accessibilityNodes(in: window).contains {
        $0.role == .button && $0.label == "「/w/a.swift」を開く"
      }
    }

    mount()
    XCTAssertTrue(try waitUntil { try showsOpenButton() }, "実在するファイルの行に出る")
    files.replace([])
    files.setBlocks(true)
    let probed = files.probed.count
    model.refreshWorkingLocation()
    XCTAssertTrue(waitUntil { files.probed.count > probed }, "前提: 確かめ直しが始まる")
    mount()
    XCTAssertTrue(try showsOpenButton(), "確かめ直しの間は、作り直した画面にも出ている")
    files.setBlocks(false)
    files.gate.signal()
    XCTAssertTrue(try waitUntil { try !showsOpenButton() }, "消えたファイルの行からは消える")
    files.replace(["/w/a.swift"])
    model.refreshWorkingLocation()
    XCTAssertTrue(try waitUntil { try showsOpenButton() }, "戻ったファイルの行に再び出る")
  }
}

private final class FakeFiles: Sendable {
  private struct State {
    var existing: Set<String>
    var probed: [String] = []
    var blocks: Bool
  }
  private let state: OSAllocatedUnfairLock<State>
  let gate = DispatchSemaphore(value: 0)

  init(_ existing: Set<String>, blocks: Bool = false) {
    state = OSAllocatedUnfairLock(initialState: State(existing: existing, blocks: blocks))
  }

  var probed: [String] { state.withLock { $0.probed } }
  func replace(_ existing: Set<String>) { state.withLock { $0.existing = existing } }
  func setBlocks(_ blocks: Bool) { state.withLock { $0.blocks = blocks } }

  func exists(_ path: String) -> Bool {
    let (result, blocks) = state.withLock { state in
      state.probed.append(path)
      return (state.existing.contains(path), state.blocks)
    }
    if blocks { gate.wait() }
    return result
  }
}
