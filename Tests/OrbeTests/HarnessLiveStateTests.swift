import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 単位 `u1`（`live-state-engine`）の純ロジック・永続互換・エンジン進捗・ストリーム導出・タブ接続中投影を守る。
///
/// 壊れると何が起きるか。完了メタが空メタ化や負値で DB 往復を壊し、既存 v2 会話が読めなくなる。
/// ライブフェーズやツール詳細・思考抜粋がログ行と食い違う。非表示子の無変化チャンクで不要更新が連発する。
/// 確認ドック展開時に許可待ち自身を裏稼働と誤判定する。接続中タブの稼働投影が欠落またはフリッカーする。
@MainActor
final class HarnessLiveStateTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  /// `HarnessTurnMeta` の非空不変条件・負値クランプ・フラット JSON 書出・既存 v2 欠落互換・部分欠落往復を守る。
  func testTurnMetaNonEmptyInvariantFlatJSONAndV2BackwardCompatibility() throws {
    XCTAssertNil(
      HarnessTurnMeta(kind: nil, model: nil, durationMs: nil),
      "3 項目すべて nil なら空メタを作らず nil を返す")
    let clamped = HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: -50)
    XCTAssertEqual(clamped.durationMs, 0, "通常生成は負値を 0 にクランプする")

    let full = HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 11_400)
    let fullEntry = HarnessEntry.outcome(
      .completed(waits: [], reportedTo: nil, held: false, meta: full))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let fullData = try encoder.encode(fullEntry)
    let fullJSON = try XCTUnwrap(
      JSONSerialization.jsonObject(with: fullData) as? [String: Any])
    XCTAssertNil(fullJSON["meta"], "ネストした meta キーを作らずフラットに書き出す")
    XCTAssertEqual(fullJSON["kind"] as? String, "claude")
    XCTAssertEqual(fullJSON["model"] as? String, "claude-opus-4-6")
    XCTAssertEqual(fullJSON["durationMs"] as? Int, 11_400)
    XCTAssertEqual(try JSONDecoder().decode(HarnessEntry.self, from: fullData), fullEntry)

    // 既存 v2 JSON（3 項目欠落）は meta == nil で復号し、再エンコードでも 3 キーを出さない。
    let legacyJSON = #"{"held":false,"outcome":"completed","type":"outcome","waits":[]}"#
    let decodedLegacy = try JSONDecoder().decode(HarnessEntry.self, from: Data(legacyJSON.utf8))
    XCTAssertEqual(
      decodedLegacy, .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: nil)))
    let reencoded = try XCTUnwrap(
      JSONSerialization.jsonObject(with: try encoder.encode(decodedLegacy)) as? [String: Any])
    XCTAssertNil(reencoded["kind"])
    XCTAssertNil(reencoded["model"])
    XCTAssertNil(reencoded["durationMs"])

    // 部分欠落（model 未取得）も正常復号・往復する。
    let partialJSON =
      #"{"durationMs":3200,"held":false,"kind":"codex","outcome":"completed","type":"outcome","waits":[]}"#
    let decodedPartial = try JSONDecoder().decode(HarnessEntry.self, from: Data(partialJSON.utf8))
    let expectedPartial = HarnessTurnMeta(kind: .codex, model: nil, durationMs: 3_200)
    XCTAssertEqual(
      decodedPartial,
      .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: expectedPartial)))
  }

  /// DB 版 2 を維持したまま完了メタあり・既存 v2 欠落・部分欠落が往復し、負の `durationMs` と型不一致は
  /// 該当会話のみ `corruptConversation` へ隔離して他会話を壊さない。
  func testConversationStoreV2MetaRoundTripAndCorruptDurationIsolation() throws {
    XCTAssertEqual(HarnessConversationPersistence.version, 2)
    let idOk = UUID().uuidString
    let idNeg = UUID().uuidString
    let idBadType = UUID().uuidString
    let fullMeta = HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 4_250)
    let partialMeta = HarnessTurnMeta(kind: .codex, model: nil, durationMs: 900)
    let okEntries: [HarnessEntry] = [
      .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: nil)),
      .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: fullMeta)),
      .outcome(.completed(waits: [], reportedTo: nil, held: false, meta: partialMeta)),
    ]
    let placeholder: [HarnessEntry] = [
      .outcome(.completed(waits: [], reportedTo: nil, held: false))
    ]
    seedEntriesForV2Test([(idOk, okEntries), (idNeg, placeholder), (idBadType, placeholder)])
    try overwriteEntryPayload(
      conversationId: idNeg,
      json:
        #"{"durationMs":-1,"held":false,"kind":"claude","outcome":"completed","type":"outcome","waits":[]}"#
    )
    try overwriteEntryPayload(
      conversationId: idBadType,
      json:
        #"{"durationMs":"bad","held":false,"kind":"claude","outcome":"completed","type":"outcome","waits":[]}"#
    )

    let reopened = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopened.close() }
    XCTAssertEqual(try reopened.loadConversation(id: idOk).sessions.first?.entries, okEntries)
    XCTAssertThrowsError(try reopened.loadConversation(id: idNeg)) { error in
      XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(idNeg))
    }
    XCTAssertThrowsError(try reopened.loadConversation(id: idBadType)) { error in
      XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(idBadType))
    }
  }

  /// `HarnessToolEntry` の表示動詞・単一 diff パス補完を守る。
  func testToolDetailVerbAndSummaryMatchingLogs() {
    struct VerbCase {
      let kind: String?
      let content: [HarnessACPToolContent]
      let expected: String
    }
    let verbCases: [VerbCase] = [
      .init(kind: "edit", content: [], expected: "Edit"),
      .init(kind: "READ", content: [], expected: "Read"),
      .init(kind: "execute", content: [], expected: "Bash"),
      .init(kind: "search", content: [], expected: "Search"),
      .init(kind: "fetch", content: [], expected: "Fetch"),
      .init(
        kind: "other", content: [.diff(path: "a.swift", oldText: "a", newText: "b")],
        expected: "Edit"),
      .init(kind: nil, content: [], expected: "Tool"),
    ]
    for item in verbCases {
      let entry = HarnessToolEntry(
        id: "t", title: "run", kind: item.kind, status: .inProgress, content: item.content,
        output: "")
      XCTAssertEqual(entry.displayVerb, item.expected)
    }

    let singleDiff = HarnessToolEntry(
      id: "t1", title: "Write", kind: "edit", status: .inProgress,
      content: [.diff(path: "Sources/Foo.swift", oldText: nil, newText: "x")], output: "")
    XCTAssertEqual(singleDiff.displaySummary, "Write  Sources/Foo.swift")

    let suffixMatch = HarnessToolEntry(
      id: "t2", title: "Foo.swift", kind: "edit", status: .inProgress,
      content: [.diff(path: "Sources/Foo.swift", oldText: nil, newText: "x")], output: "")
    XCTAssertEqual(suffixMatch.displaySummary, "Sources/Foo.swift")

    let multiDiff = HarnessToolEntry(
      id: "t3", title: "Edit files", kind: "edit", status: .inProgress,
      content: [
        .diff(path: "a.swift", oldText: nil, newText: "1"),
        .diff(path: "b.swift", oldText: nil, newText: "2"),
      ], output: "")
    XCTAssertEqual(multiDiff.displaySummary, "Edit files")
  }

  /// `HarnessTranscript` の思考抜粋（空行スキップ・上限 120）と `activeWorkingPhase` の優先順を守る。
  func testThoughtExcerptAndActiveWorkingPhasePriority() {
    XCTAssertEqual(
      HarnessTranscript.extractThoughtExcerpt(from: "\n   \n\u{0007}\n  最初の思考行  \n2 行目"),
      "最初の思考行")
    XCTAssertNil(HarnessTranscript.extractThoughtExcerpt(from: " \n\t\n "))
    let longLine = String(repeating: "あ", count: 150)
    XCTAssertLessThanOrEqual(
      (HarnessTranscript.extractThoughtExcerpt(from: longLine) ?? "").unicodeScalars.count, 120)

    let transcript = HarnessTranscript()
    transcript.startTurn()
    XCTAssertEqual(transcript.activeWorkingPhase, .waitingResponse)
    transcript.apply(.agentThoughtChunk("設計を確認"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .thinking)
    XCTAssertEqual(transcript.activeThoughtExcerpt, "設計を確認")

    transcript.apply(
      .toolCall(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: "swift test", name: nil, kind: "execute",
          status: .inProgress, content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .runningTool)
    XCTAssertEqual(
      transcript.activeToolDetail, HarnessLiveToolDetail(verb: "Bash", summary: "swift test"))
    XCTAssertNil(transcript.activeThoughtExcerpt)

    transcript.apply(.agentMessageChunk("回答本文"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .streaming, "実行中ツール併存でも message が最優先")

    transcript.apply(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: nil, name: nil, kind: nil, status: .completed,
          content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .waitingResponse, "ツール完了直後は応答待ちへ戻る")
  }

  /// `HarnessSessionState` の 4 述語（`isWorkingState`・`isActiveExecution`・`isWaitingInput`・
  /// `requiresCloseConfirmation`）を 10 値すべてで検証する。
  func testSessionStateClassificationPredicatesAcrossAllTenStates() {
    let working: Set<HarnessSessionState> = [.connecting, .working, .waitingChild, .waitingParent]
    let active: Set<HarnessSessionState> = [.connecting, .working]
    let waitingInput: Set<HarnessSessionState> = [.permission, .waitingUser]
    let all: [HarnessSessionState] = [
      .connecting, .working, .permission, .waitingUser, .waitingParent, .waitingChild,
      .done, .cancelled, .failed, .idle,
    ]
    for state in all {
      XCTAssertEqual(state.isWorkingState, working.contains(state), state.rawValue)
      XCTAssertEqual(state.isActiveExecution, active.contains(state), state.rawValue)
      XCTAssertEqual(state.isWaitingInput, waitingInput.contains(state), state.rawValue)
      XCTAssertEqual(
        state.requiresCloseConfirmation,
        working.contains(state) || waitingInput.contains(state),
        state.rawValue)
    }
  }

  private func seedEntriesForV2Test(_ rows: [(String, [HarnessEntry])]) {
    let stamp = Date(timeIntervalSince1970: 1_800_000_000)
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    for (cid, entries) in rows {
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: cid, cwd: "/repo", workspaceId: Support.defaultWorkspaceId,
            workspaceRootPath: "/repo", title: "v2", createdAt: stamp, updatedAt: stamp,
            clearClosure: false,
            sessions: [
              .init(
                id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
                model: "claude-opus-4-6", agentSessionId: "a1", startSeq: 0, newEntries: entries)
            ])))
    }
  }

  private func overwriteEntryPayload(conversationId: String, json: String) throws {
    let dbURL = try harnessConversationsFolder().appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbURL)
    try raw.run(
      "UPDATE entries SET payload_json = ? WHERE conversation_id = ?",
      [.text(json), .text(conversationId)])
  }
}
