import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスのライブ進捗導出・完了メタ互換・非表示子差分配信・確認ドック裏稼働判定・接続中状態投影を守る。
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

  /// `HarnessTurnMeta` の非空不変条件・負値クランプ・フラット JSON 書出・既存 v2 欠落互換・
  /// 部分欠落・`durationMs == 0` 境界の往復を守る。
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

    // 部分欠落（model 未取得）と下限境界 durationMs == 0 も正常復号・往復する。
    let zeroPartialJSON =
      #"{"durationMs":0,"held":false,"kind":"codex","outcome":"completed","type":"outcome","waits":[]}"#
    let decodedPartial = try JSONDecoder().decode(
      HarnessEntry.self, from: Data(zeroPartialJSON.utf8))
    let expectedPartial = HarnessTurnMeta(kind: .codex, model: nil, durationMs: 0)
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

  /// `HarnessToolEntry.liveDetail`（ライブ帯・チップ）の表示動詞・単一 diff パス補完・無害化が
  /// `HarnessStreamEntryMapper.mapToolLog`（ログ行）と一致することを守る。
  func testToolLiveDetailMatchesLogMappingVerbAndDiffSummary() {
    struct ToolCase {
      let title: String
      let kind: String?
      let content: [HarnessACPToolContent]
      let verb: String
      let summary: String
    }
    let diffA = HarnessACPToolContent.diff(path: "Sources/Foo.swift", oldText: "a", newText: "b")
    let diffB = HarnessACPToolContent.diff(path: "Sources/Bar.swift", oldText: nil, newText: "c")
    let dirtyDiff = HarnessACPToolContent.diff(
      path: "src/\u{202E}a\n.swift", oldText: nil, newText: "x")
    let cases: [ToolCase] = [
      .init(
        title: "Write", kind: "edit", content: [diffA], verb: "Edit",
        summary: "Write  Sources/Foo.swift"),
      .init(
        title: "Foo.swift", kind: "READ", content: [diffA], verb: "Read",
        summary: "Sources/Foo.swift"),
      .init(
        title: "Edit Sources/Foo.swift", kind: "edit", content: [diffA], verb: "Edit",
        summary: "Edit Sources/Foo.swift"),
      .init(title: "", kind: "other", content: [diffA], verb: "Edit", summary: "Sources/Foo.swift"),
      .init(
        title: "Edit files", kind: "edit", content: [diffA, diffB], verb: "Edit",
        summary: "Edit files"),
      .init(title: "swift test", kind: "execute", content: [], verb: "Bash", summary: "swift test"),
      .init(title: "grep", kind: "search", content: [], verb: "Search", summary: "grep"),
      .init(title: "GET", kind: "fetch", content: [], verb: "Fetch", summary: "GET"),
      .init(title: "misc", kind: nil, content: [], verb: "Tool", summary: "misc"),
      .init(
        title: "edit\n\u{202E}", kind: "edit", content: [dirtyDiff], verb: "Edit",
        summary: "edit  src/a .swift"),
    ]
    let context = makeToolLogContext()
    let loc = LocalizationStore(language: .ja)
    for (idx, item) in cases.enumerated() {
      let entry = HarnessToolEntry(
        id: "t\(idx)", title: item.title, kind: item.kind, status: .inProgress,
        content: item.content, output: "")
      let detail = entry.liveDetail
      let log = HarnessStreamEntryMapper.mapToolLog(
        id: "l\(idx)", tool: entry, isPending: true, context: context)
      XCTAssertEqual(detail, HarnessLiveToolDetail(verb: item.verb, summary: item.summary))
      XCTAssertEqual(log.verb.resolve(with: loc), detail.verb, "ログ行とライブ詳細の動詞が一致する")
      XCTAssertEqual(log.main.resolve(with: loc), detail.summary, "ログ行とライブ詳細の要約が一致する")
    }
  }

  /// `HarnessTranscript` の思考抜粋（空行・制御文字スキップ、分割到着、上限 120）と
  /// `activeWorkingPhase`・並列実行中ツール切替・完了後遅延更新での非復帰を守る。
  func testThoughtExcerptAndActiveWorkingPhaseWithParallelToolsAndDelayedUpdates() {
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

    // 空行のみの先頭思考チャンク → 本文 1 行目到着 → 2 行目追加でも 1 行目を維持。
    transcript.apply(.agentThoughtChunk("\n  \n"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .thinking)
    XCTAssertNil(transcript.activeThoughtExcerpt)
    transcript.apply(.agentThoughtChunk("設計を確認"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeThoughtExcerpt, "設計を確認")
    transcript.apply(.agentThoughtChunk("\n2行目の詳細"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeThoughtExcerpt, "設計を確認")

    verifyParallelToolDetailAndDelayedUpdate(in: transcript)
  }

  private func verifyParallelToolDetailAndDelayedUpdate(in transcript: HarnessTranscript) {
    transcript.apply(
      .toolCall(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: "README.md", name: nil, kind: "read",
          status: .inProgress, content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .runningTool)
    XCTAssertEqual(
      transcript.activeToolDetail, HarnessLiveToolDetail(verb: "Read", summary: "README.md"))
    XCTAssertNil(transcript.activeThoughtExcerpt)

    // 2 本目のツール並列開始で最後発へ切り替わり、message 到着時は streaming が最優先。
    transcript.apply(
      .toolCall(
        HarnessACPToolCallInfo(
          toolCallId: "t2", title: "swift test", name: nil, kind: "execute",
          status: .inProgress, content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(
      transcript.activeToolDetail, HarnessLiveToolDetail(verb: "Bash", summary: "swift test"))
    transcript.apply(.agentMessageChunk("回答本文"), kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .streaming, "実行中ツール併存でも message が最優先")

    // 後発 t2 完了で進行中発話が確定し、残存ツール t1 へ戻る。t1 完了で応答待ちへ戻る。
    transcript.apply(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t2", title: nil, name: nil, kind: nil, status: .completed,
          content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .runningTool)
    XCTAssertEqual(
      transcript.activeToolDetail, HarnessLiveToolDetail(verb: "Read", summary: "README.md"))
    transcript.apply(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: nil, name: nil, kind: nil, status: .completed,
          content: nil, rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .waitingResponse, "全ツール完了直後は応答待ちへ戻る")
    XCTAssertNil(transcript.activeToolDetail)

    // 完了済みツールへの遅延 content 到着で runningTool へ戻らない。
    transcript.apply(
      .toolCallUpdate(
        HarnessACPToolCallInfo(
          toolCallId: "t1", title: nil, name: nil, kind: nil, status: nil,
          content: [.text("late output")], rawInput: nil, meta: nil)),
      kind: .claude, exposedTools: [])
    XCTAssertEqual(transcript.activeWorkingPhase, .waitingResponse)
    XCTAssertNil(transcript.activeToolDetail)
  }

  private func makeToolLogContext() -> HarnessStreamEntryMapper.Context {
    HarnessStreamEntryMapper.Context(
      isRootSession: true,
      sessionsById: [:],
      activeGroups: [],
      activeInquiries: [],
      sessionWaits: [],
      markdownBlocks: { _ in [] },
      diffResult: { HarnessDiffBuilder.build(oldText: $0, newText: $1) }
    )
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
