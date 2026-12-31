import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 子エージェントのモデル使い分け。落ちると、エージェントが順位や用途を取り違えるか、起動できないモデルを指定する。
extension HarnessPromptComposerTests {
  func testModelPriorityNotesReachOnlySessionsThatCanStartChildren() throws {
    let base = TestScratch.caseDir.appendingPathComponent("priority-notes", isDirectory: true)
    let store = HarnessConfigStore.open()
    defer { store.close() }
    func section(
      _ session: HarnessPromptSessionContext, chain: [HarnessFallbackCandidate]
    ) throws -> HarnessPromptSection? {
      try store.setGlobalFallbackPriority(chain)
      let config = store.snapshot()
      let catalog = loadRuntime(
        tabCwd: base.path, workspaceRootPath: base.path, workspaceId: nil, userRoot: base,
        config: config)
      return HarnessPromptComposer.composeForRuntime(
        kind: .claude, session: session, workspaceId: nil, preloaded: catalog, config: config
      ).sections.first { $0.kind == .modelPriorityNotes }
    }
    let chain = [
      HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7", note: "設計・調査"),
      HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
      HarnessFallbackCandidate(kind: .agy, model: "agy-gemini-pro", note: "大規模コード読解"),
    ]

    let root = try XCTUnwrap(section(.root(agent: nil), chain: chain))
    let rows = root.body.split(separator: "\n").filter { $0.first?.isNumber == true }
    XCTAssertEqual(rows.count, chain.count, "メモの無い候補も順位に含める")
    for (index, (row, candidate)) in zip(rows, chain).enumerated() {
      XCTAssertTrue(row.hasPrefix("\(index + 1)."), "\(row)")
      XCTAssertTrue(row.contains("`\(candidate.kind.rawValue)`"), "\(row)")
      XCTAssertTrue(row.contains("`\(candidate.model)`"), "子の起動に渡せるモデル ID を示す: \(row)")
      XCTAssertEqual(
        chain.compactMap(\.note).filter { row.contains($0) }, [candidate.note].compactMap(\.self),
        "メモはその候補の行だけに示す")
    }

    XCTAssertEqual(try section(.child(agent: nil, canSpawnAgent: true), chain: chain), root)
    XCTAssertNil(
      try section(.child(agent: nil, canSpawnAgent: false), chain: chain), "子を起動できない会話へ送らない")
    XCTAssertNil(
      try section(.root(agent: nil), chain: [chain[1]]), "メモが 1 件も無ければ節を出さない")
  }
}
