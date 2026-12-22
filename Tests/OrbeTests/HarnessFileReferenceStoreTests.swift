import OrbeTestSupport
import XCTest
import os

@testable import Orbe

/// ログが指すファイルの実在確認（候補の優先順・合流・再検証・手放した確認の結果の破棄）を守る。
///
/// 壊れると何が起きるか。消えたファイルに「開く ›」が残る。同じ行の確認が何度もディスクを読む。
@MainActor
final class HarnessFileReferenceStoreTests: OrbeTestCase {
  private let scope = HarnessFileReferenceScope(cwd: "/w/sub", worktreeRoot: "/w", revision: 1)

  private func key(_ path: String) -> HarnessFileReferenceKey {
    HarnessFileReferenceKey(path: path, scope: scope)
  }

  func testResolvesFirstExistingCandidateAndCachesResult() async {
    let files = FakeFiles(["/w/a.swift"])
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    XCTAssertNil(store.cached(key("a.swift")))

    let found = await store.resolve(key("a.swift"))
    XCTAssertEqual(found.path, "/w/a.swift", "cwd に無ければ worktree の根で探す")
    XCTAssertEqual(store.cached(key("a.swift")), found)
    let missing = await store.resolve(key("b.swift"))
    XCTAssertNil(missing.path)
    XCTAssertEqual(store.cached(key("b.swift")), missing, "実在しない結果もキャッシュする")

    let count = files.probed.count
    _ = await store.resolve(key("a.swift"))
    XCTAssertEqual(files.probed.count, count)
  }

  func testInvalidateRechecks() async {
    let files = FakeFiles(["/w/sub/a.swift"])
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    _ = await store.resolve(key("a.swift"))
    files.replace([])
    store.invalidate()
    XCTAssertNil(store.cached(key("a.swift")))
    let gone = await store.resolve(key("a.swift"))
    XCTAssertNil(gone.path)
  }

  /// 同じキーの確認中は合流し、手放した確認の結果はキャッシュへ書き込まない。
  func testConcurrentChecksJoinAndReleasedResultIsNotStored() async {
    let files = FakeFiles(["/w/sub/a.swift"], blocks: true)
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    let first = Task { await store.resolve(self.key("a.swift")) }
    let second = Task { await store.resolve(self.key("a.swift")) }
    while files.probed.isEmpty { await Task.yield() }
    for _ in 0..<20 { await Task.yield() }
    store.invalidate()
    files.gate.signal()
    let results = await [first.value, second.value]
    XCTAssertEqual(results.map(\.path), ["/w/sub/a.swift", "/w/sub/a.swift"])
    XCTAssertEqual(files.probed, ["/w/sub/a.swift"], "確認は 1 回に合流する")
    XCTAssertNil(store.cached(key("a.swift")))
  }

  func testRefreshWorkingLocationAdvancesScopeAndDropsCache() {
    let files = FakeFiles(["/w/a.swift"])
    let store = HarnessFileReferenceStore(fileExists: { files.exists($0) })
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/w", fileReferenceStore: store)
    let before = model.fileReferenceScope
    XCTAssertEqual(before.cwd, "/w")
    let key = HarnessFileReferenceKey(path: "a.swift", scope: before)
    XCTAssertEqual(store.resolveSync(key).path, "/w/a.swift")

    model.refreshWorkingLocation()
    XCTAssertGreaterThan(model.fileReferenceScope.revision, before.revision, "作業場所が同じでも確認し直す")
    XCTAssertNil(store.cached(key))
  }
}

/// 確認の呼び出しを記録し、`gate` を閉じている間は待たせるフェイク。
private final class FakeFiles: Sendable {
  private struct State {
    var existing: Set<String>
    var probed: [String] = []
  }
  private let state: OSAllocatedUnfairLock<State>
  let gate = DispatchSemaphore(value: 0)
  let blocks: Bool

  init(_ existing: Set<String>, blocks: Bool = false) {
    state = OSAllocatedUnfairLock(initialState: State(existing: existing))
    self.blocks = blocks
  }

  var probed: [String] { state.withLock { $0.probed } }
  func replace(_ existing: Set<String>) { state.withLock { $0.existing = existing } }

  func exists(_ path: String) -> Bool {
    let result = state.withLock { state in
      state.probed.append(path)
      return state.existing.contains(path)
    }
    if blocks { gate.wait() }
    return result
  }
}
