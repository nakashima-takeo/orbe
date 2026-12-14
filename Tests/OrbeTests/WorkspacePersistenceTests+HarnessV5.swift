import Foundation
import OrbeEditorCore
import XCTest

@testable import Orbe

/// `workspaces.json` v5 の厳格種別化（`kind` 必須・異種キー禁止・正規大文字 UUID）と
/// v4 → v5 の無損失移行および寛容デコード共有を守る。
///
/// 壊れると何が起きるか。破損・手編集のハーネスタブが端末タブへ無言誤変換される。
/// 既存 v4 構成のワークスペース設定・エディター状態・ボード構成がアップグレードで失われる。
extension WorkspacePersistenceTests {
  private func quarantineFiles() throws -> [URL] {
    let dir = try workspacesFile().deletingLastPathComponent()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
    return names.filter { $0.hasPrefix("workspaces-broken-") && $0.hasSuffix(".json") }
      .sorted().map { dir.appendingPathComponent($0) }
  }

  private func loadRawJSON(_ json: String) throws -> WorkspacesFile? {
    let url = try workspacesFile()
    for existing in try quarantineFiles() {
      try? FileManager.default.removeItem(at: existing)
    }
    try Data(json.utf8).write(to: url)
    return WorkspacePersistence.load()
  }

  private func v5JSON(tab: String) -> String {
    """
    {"version":5,"activeWorkspace":0,"workspaces":[\
    {"name":"main","rootPath":"/repo","activeTab":0,"tabs":[\(tab)]}]}
    """
  }

  /// 端末＋ハーネス混在の v5 は往復で等しく、小文字 UUID 入力は保存時に正規大文字 36 文字へ統一される。
  func testV5MixedTabsRoundTripNormalizesLowercaseConversationId() throws {
    let lower = "550e8400-e29b-41d4-a716-446655440000"
    let expectedId = try XCTUnwrap(UUID(uuidString: lower))
    let json = """
      {"version":5,"activeWorkspace":0,"workspaces":[{\
      "name":"main","rootPath":"/repo","activeTab":1,"tabs":[\
      {"kind":"terminal","cwd":"/repo/a","agent":{"command":"claude","sessionId":"s-1"},"explicitTitle":"term"},\
      {"kind":"harness","cwd":"/repo/b","conversationId":"\(lower)","explicitTitle":"design"}\
      ]}]}
      """
    let loaded = try XCTUnwrap(try loadRawJSON(json))
    XCTAssertEqual(loaded.version, WorkspacePersistence.version)
    XCTAssertEqual(
      loaded.workspaces[0].tabs,
      [
        .terminal(
          cwd: "/repo/a", agent: AgentSession(command: "claude", sessionId: "s-1"),
          explicitTitle: "term"),
        .harness(cwd: "/repo/b", conversationId: expectedId, explicitTitle: "design"),
      ])

    WorkspacePersistence.save(loaded)
    let savedText = try String(contentsOf: workspacesFile(), encoding: .utf8)
    XCTAssertTrue(
      savedText.contains("\"\(expectedId.uuidString)\""),
      "保存時は正規大文字 36 文字 UUID で書く")
    XCTAssertFalse(savedText.contains("\"\(lower)\""), "小文字 UUID のまま保存しない")
    XCTAssertEqual(WorkspacePersistence.load(), loaded)
  }

  /// v5 で種別欠落・未知種別・異種キー混入（`null` 含む）・非 UUID を含むファイルは拒否して退避する。
  func testV5RejectsAndQuarantinesInvalidOrCrossKindTabFields() throws {
    let validId = "550E8400-E29B-41D4-A716-446655440000"
    let invalidTabs: [(label: String, json: String)] = [
      ("kind 欠落", #"{"cwd":"/repo"}"#),
      ("未知 kind", #"{"kind":"browser","cwd":"/repo"}"#),
      (
        "terminal に conversationId 値",
        #"{"kind":"terminal","cwd":"/repo","conversationId":"\#(validId)"}"#
      ),
      (
        "terminal に conversationId null",
        #"{"kind":"terminal","cwd":"/repo","conversationId":null}"#
      ),
      (
        "harness に agent 値",
        #"{"kind":"harness","cwd":"/repo","conversationId":"\#(validId)","agent":{"command":"claude"}}"#
      ),
      (
        "harness に agent null",
        #"{"kind":"harness","cwd":"/repo","conversationId":"\#(validId)","agent":null}"#
      ),
      ("harness に conversationId 欠落", #"{"kind":"harness","cwd":"/repo"}"#),
      ("harness に conversationId null", #"{"kind":"harness","cwd":"/repo","conversationId":null}"#),
      ("harness に非 UUID", #"{"kind":"harness","cwd":"/repo","conversationId":"not-a-uuid"}"#),
      (
        "harness にハイフン無し 32 桁",
        #"{"kind":"harness","cwd":"/repo","conversationId":"550E8400E29B41D4A716446655440000"}"#
      ),
    ]
    for item in invalidTabs {
      let raw = v5JSON(tab: item.json)
      XCTAssertNil(try loadRawJSON(raw), "\(item.label) は拒否される")
      let files = try quarantineFiles()
      XCTAssertEqual(files.count, 1, "\(item.label) の原本が退避される")
      let preserved = try String(contentsOf: try XCTUnwrap(files.first), encoding: .utf8)
      XCTAssertEqual(preserved, raw, "\(item.label) の退避内容が原本と一致する")
    }
  }

  /// v4 は全 11 項目とトップレベル項目を無損失で v5 の端末タブへ移行し、既存 8 項目の寛容デコードも共有する。
  func testV4MigratesAllFieldsLosslesslyAndPreservesLenientDecoding() throws {
    let wsId = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    let homeId = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    let widget = try XCTUnwrap(BoardWidget.allCases.first)
    let json = makeV4MigrationJSON(wsId: wsId, homeId: homeId, widgetKind: widget.rawValue)

    let loaded = try XCTUnwrap(try loadRawJSON(json))
    XCTAssertEqual(loaded.version, WorkspacePersistence.version)
    XCTAssertEqual(loaded.activeWorkspace, 1)
    XCTAssertEqual(loaded.windowSize, WindowSize(width: 1280, height: 800))
    XCTAssertEqual(loaded.homeWorkspaceId, homeId)

    let full = loaded.workspaces[0]
    XCTAssertEqual(full.id, wsId)
    XCTAssertTrue(full.boardSelected)
    XCTAssertEqual(full.lastUsedAt, Date(timeIntervalSinceReferenceDate: 1000))
    XCTAssertEqual(full.lastWorktreeBase, "main")
    XCTAssertEqual(full.settingsOverride?[SettingKeys.fontSize], 15)
    XCTAssertEqual(full.boardWidgets, [widget])
    XCTAssertEqual(full.groups.count, 1)
    XCTAssertEqual(full.groups[0].editor.search.pattern, "needle")
    XCTAssertEqual(
      full.tabs,
      [
        .terminal(
          cwd: "/repo/sub", agent: AgentSession(command: "claude", sessionId: "s-42"),
          explicitTitle: "memo")
      ])

    let lenient = loaded.workspaces[1]
    XCTAssertFalse(lenient.boardSelected)
    XCTAssertNil(lenient.lastWorktreeBase)
    XCTAssertNil(lenient.settingsOverride)
    XCTAssertEqual(lenient.boardWidgets, [widget])
    XCTAssertEqual(lenient.groups.map(\.root), ["/ok"])
    XCTAssertEqual(lenient.tabs, [.terminal(cwd: "/other")])

    WorkspacePersistence.save(loaded)
    XCTAssertEqual(WorkspacePersistence.load(), loaded, "移行後の再保存・再読込も一致する")
  }

  private func makeV4MigrationJSON(wsId: UUID, homeId: UUID, widgetKind: String) -> String {
    """
    {
      "version": 4,
      "activeWorkspace": 1,
      "windowSize": {"width": 1280, "height": 800},
      "homeWorkspaceId": "\(homeId.uuidString)",
      "workspaces": [
        {
          "name": "full", "rootPath": "/repo", "activeTab": 0, "boardSelected": true,
          "persistentId": "\(wsId.uuidString)", "lastUsedAt": 1000, "lastWorktreeBase": "main",
          "settingsOverride": {"font-size": 15, "unknown-key": true},
          "boardWidgets": [{"kind": "\(widgetKind)"}],
          "groups": [{
            "root": "/repo",
            "editor": {
              "open": ["/repo/a.swift"], "active": "/repo/a.swift", "preview": "/repo/a.swift",
              "screen": "files",
              "search": {"pattern": "needle", "matchCase": true, "wholeWord": false, "isRegex": false}
            }
          }],
          "tabs": [{
            "cwd": "/repo/sub",
            "agent": {"command": "claude", "sessionId": "s-42"},
            "explicitTitle": "memo"
          }]
        },
        {
          "name": "lenient", "rootPath": "/other", "activeTab": 0, "boardSelected": "bad",
          "persistentId": "not-uuid", "lastWorktreeBase": 123, "settingsOverride": "bad",
          "boardWidgets": [{"kind": "unknown-widget"}, {"kind": "\(widgetKind)"}],
          "groups": [{"root": "/broken", "editor": {}}, {"root": "/ok", "editor": {"screen": "changes"}}],
          "tabs": [{"cwd": "/other"}]
        }
      ]
    }
    """
  }

  /// v4 タブに `kind` または `conversationId`（`null` 含む）が混入していれば拒否して退避する。
  func testV4RejectsAndQuarantinesKindOrConversationIdFields() throws {
    let validId = "550E8400-E29B-41D4-A716-446655440000"
    let invalidTabs = [
      #"{"kind":"terminal","cwd":"/repo"}"#,
      #"{"kind":null,"cwd":"/repo"}"#,
      #"{"cwd":"/repo","conversationId":"\#(validId)"}"#,
      #"{"cwd":"/repo","conversationId":null}"#,
    ]
    for tab in invalidTabs {
      let raw = """
        {"version":4,"activeWorkspace":0,"workspaces":[\
        {"name":"main","rootPath":"/repo","activeTab":0,"tabs":[\(tab)]}]}
        """
      XCTAssertNil(try loadRawJSON(raw), "v4 の不正混入タブは拒否される: \(tab)")
      XCTAssertEqual(try quarantineFiles().count, 1, "原本が退避される: \(tab)")
    }
  }

  /// `loadOutcome()` は不在・空構成（`.absentOrEmpty`）と読込不能・破損・厳格拒否・非互換版（`.unusable`）を区別する。
  func testLoadOutcomeDistinguishesLoadedAbsentEmptyAndUnusable() throws {
    let url = try workspacesFile()
    try? FileManager.default.removeItem(at: url)
    XCTAssertEqual(WorkspacePersistence.loadOutcome(), .absentOrEmpty)
    XCTAssertTrue(try quarantineFiles().isEmpty)

    let emptyJSON =
      #"{"version":\#(WorkspacePersistence.version),"activeWorkspace":0,"workspaces":[]}"#
    try Data(emptyJSON.utf8).write(to: url)
    XCTAssertEqual(WorkspacePersistence.loadOutcome(), .absentOrEmpty)
    XCTAssertTrue(try quarantineFiles().isEmpty, "空 workspaces は退避しない")

    let unusableCases: [(label: String, json: String)] = [
      ("破損 JSON", "{broken"),
      ("v5 厳格デコード拒否", v5JSON(tab: #"{"cwd":"/repo"}"#)),
      ("非互換バージョン", #"{"version":99,"activeWorkspace":0,"workspaces":[]}"#),
    ]
    for item in unusableCases {
      for existing in try quarantineFiles() { try? FileManager.default.removeItem(at: existing) }
      try Data(item.json.utf8).write(to: url)
      XCTAssertEqual(WorkspacePersistence.loadOutcome(), .unusable, item.label)
      XCTAssertEqual(try quarantineFiles().count, 1, "\(item.label) は退避される")
    }

    let valid = v5JSON(tab: #"{"kind":"terminal","cwd":"/repo"}"#)
    try Data(valid.utf8).write(to: url)
    guard case .loaded(let file) = WorkspacePersistence.loadOutcome() else {
      return XCTFail("有効な v5 は .loaded を返す")
    }
    XCTAssertEqual(file.workspaces.count, 1)
  }
}
