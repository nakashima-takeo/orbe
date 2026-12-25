import XCTest

@testable import Orbe

final class CompletionLearningTests: OrbeTestCase {
  private let now: Double = 1_000_000
  private let scopes = CompletionLearning.LearningScopes(staticScope: "git", dynamicScope: "git")

  private func choice(_ value: String, type: String? = "subcommand") -> CompletionChoice {
    CompletionChoice(value: value, description: "", insertValue: nil, type: type)
  }

  private func key(_ candidate: String, scope: String = "git") -> String {
    scope + CompletionLearning.separator + candidate
  }

  private func names(_ choices: [CompletionChoice]) -> [String] { choices.map(\.value) }

  func testMoreFrequentRanksHigher() {
    var store = LearningStore.empty
    store = XCTUnwrap2(
      CompletionLearning.record(
        scopes: scopes, candidate: "commit", type: "subcommand", now: now, into: store))
    store = XCTUnwrap2(
      CompletionLearning.record(
        scopes: scopes, candidate: "commit", type: "subcommand", now: now, into: store))
    store = XCTUnwrap2(
      CompletionLearning.record(
        scopes: scopes, candidate: "checkout", type: "subcommand", now: now, into: store))
    let ranked = CompletionLearning.rank(
      [choice("checkout"), choice("commit")], query: "", scopes: scopes, store: store, now: now)
    XCTAssertEqual(names(ranked), ["commit", "checkout"], "accept 回数が多い候補が上")
  }

  func testMoreRecentRanksHigherAtSameCount() {
    var store = LearningStore.empty
    store.entries[key("commit")] = LearningEntry(
      count: 1, lastUsed: now - CompletionLearning.halfLife * 4)
    store.entries[key("checkout")] = LearningEntry(count: 1, lastUsed: now)
    let ranked = CompletionLearning.rank(
      [choice("commit"), choice("checkout")], query: "", scopes: scopes, store: store, now: now)
    XCTAssertEqual(names(ranked), ["checkout", "commit"], "count 同数なら直近 accept が上")
  }

  func testExactMatchOutranksLearnedPrefix() {
    var store = LearningStore.empty
    for _ in 0..<50 {
      store = XCTUnwrap2(
        CompletionLearning.record(
          scopes: scopes, candidate: "commit", type: "subcommand", now: now, into: store))
    }
    let ranked = CompletionLearning.rank(
      [choice("commit"), choice("co")], query: "co", scopes: scopes, store: store, now: now)
    XCTAssertEqual(names(ranked), ["co", "commit"], "完全一致は学習スコアに関わらず前方一致より上")
  }

  func testEmptyStoreWithQueryPreservesInputOrder() {
    let input = [choice("commit"), choice("config"), choice("checkout")]
    let ranked = CompletionLearning.rank(input, query: "c", scopes: scopes, store: .empty, now: now)
    XCTAssertEqual(names(ranked), names(input), "同一致品質・学習ゼロは元順を安定保持")
  }

  func testStaticCandidateKeyedByCommandPathNotSharedAcrossSubcommands() {
    let commitScopes = CompletionLearning.scopes(commandPath: ["git", "commit"])
    let store = XCTUnwrap2(
      CompletionLearning.record(
        scopes: commitScopes, candidate: "--verbose", type: "option", now: now, into: .empty))
    XCTAssertNotNil(store.entries[key("--verbose", scope: "git commit")], "キーは確定コマンド列")
    XCTAssertNil(store.entries[key("--verbose")], "dynamicScope（git）側には記録されない")
    let rebaseScopes = CompletionLearning.scopes(commandPath: ["git", "rebase"])
    XCTAssertNil(
      store.entries[
        CompletionLearning.scope(for: "option", in: rebaseScopes)
          + CompletionLearning.separator + "--verbose"],
      "サブコマンド間で静的学習は共有されない")
  }

  func testDynamicCandidateSharedAcrossSubcommands() {
    let switchScopes = CompletionLearning.scopes(commandPath: ["git", "switch"])
    let store = XCTUnwrap2(
      CompletionLearning.record(
        scopes: switchScopes, candidate: "feature-x", type: nil, now: now, into: .empty))
    XCTAssertNotNil(store.entries[key("feature-x")], "動的キーは root 1語スコープ")
    let rebaseScopes = CompletionLearning.scopes(commandPath: ["git", "rebase"])
    XCTAssertNotNil(
      store.entries[
        CompletionLearning.scope(for: nil, in: rebaseScopes)
          + CompletionLearning.separator + "feature-x"],
      "別サブコマンドの dynamicScope から同じキーが引ける")
  }

  func testRecordExcludesRelativeNavigation() {
    XCTAssertNil(
      CompletionLearning.record(
        scopes: scopes, candidate: "../", type: "folder", now: now, into: .empty),
      "相対ナビゲーション（../）は記録しない")
  }

  func testScopesDerivation() {
    XCTAssertEqual(
      CompletionLearning.scopes(commandPath: ["git"]),
      CompletionLearning.LearningScopes(staticScope: "git", dynamicScope: "git"))
    XCTAssertEqual(
      CompletionLearning.scopes(commandPath: ["git", "commit"]),
      CompletionLearning.LearningScopes(staticScope: "git commit", dynamicScope: "git"))
    XCTAssertEqual(
      CompletionLearning.scopes(commandPath: []),
      CompletionLearning.LearningScopes(staticScope: "", dynamicScope: ""))
  }

  func testScopesLowercaseBothLayers() {
    XCTAssertEqual(
      CompletionLearning.scopes(commandPath: ["Git", "Commit"]),
      CompletionLearning.LearningScopes(staticScope: "git commit", dynamicScope: "git"))
  }

  func testEvictsLowestFrecencyWhenOverCapacity() {
    var store = LearningStore.empty
    for i in 0..<CompletionLearning.maxEntries {
      store.entries[key("c\(i)")] = LearningEntry(count: 5, lastUsed: now)
    }
    let weak = key("weak")
    store.entries[weak] = LearningEntry(count: 1, lastUsed: now - CompletionLearning.halfLife * 10)
    XCTAssertEqual(store.entries.count, CompletionLearning.maxEntries + 1)
    let next = XCTUnwrap2(
      CompletionLearning.record(
        scopes: scopes, candidate: "fresh", type: "subcommand", now: now, into: store))
    XCTAssertEqual(next.entries.count, CompletionLearning.maxEntries, "上限に収まる")
    XCTAssertNil(next.entries[weak], "frecency 最小のエントリが退避される")
    XCTAssertNotNil(next.entries[key("fresh")], "新規は残る")
  }

  override func tearDownWithError() throws {
    let url = try XCTUnwrap(CompletionLearning.fileURL)
    try? FileManager.default.removeItem(at: url)
    try super.tearDownWithError()
  }

  func testPersistenceRoundTrip() {
    var store = LearningStore.empty
    store.entries[key("commit")] = LearningEntry(count: 3, lastUsed: now)
    CompletionLearning.save(store)
    XCTAssertEqual(CompletionLearning.load(), store, "保存→読込で一致")
  }

  func testLoadMissingFileReturnsEmpty() throws {
    let url = try XCTUnwrap(CompletionLearning.fileURL)
    try? FileManager.default.removeItem(at: url)
    XCTAssertEqual(CompletionLearning.load(), .empty, "欠落は空ストア（新規ユーザ回帰なし）")
  }

  private func XCTUnwrap2(
    _ store: LearningStore?, file: StaticString = #filePath, line: UInt = #line
  )
    -> LearningStore
  {
    guard let store else {
      XCTFail("record が nil を返した（記録されるはず）", file: file, line: line)
      return .empty
    }
    return store
  }
}
