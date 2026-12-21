import Foundation
import XCTest

@testable import Orbe

/// 外部 MCP サーバーの除外の表示（初回接続ログは除外があるときだけ警告として出る・ハンドオフ境界の注記と展開行）と、
/// 除外記録を持たない過去の会話記録の読込を守る。
///
/// 壊れると何が起きるか: 初回接続で外したサーバーに気づけない、除外の無い初回接続が毎回ログに出て履歴が騒がしくなる、
/// 過去の会話を開けなくなる。
extension HarnessStreamStateAndMappingTests {
  private static let excluded: [HarnessExcludedMCPServer] = [
    .init(name: "ext-http", reason: .httpUnsupported),
    .init(name: "missing", reason: .commandNotFound),
  ]

  func testFirstConnectionLogAppearsOnlyWithMCPExclusions() throws {
    let context = makeMapperContext(sessions: [])
    var connected = HarnessConnectedEntry(
      resumed: false, agent: "acp", version: "1", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], model: nil)
    XCTAssertTrue(
      HarnessStreamEntryMapper.mapCommitted([.connected(connected)], context: context).items
        .isEmpty)

    connected.excludedMCPServers = Self.excluded
    let items = HarnessStreamEntryMapper.mapCommitted([.connected(connected)], context: context)
      .items
    let log = try unwrapLog(try XCTUnwrap(items.first))
    XCTAssertEqual(log.dot, .warning)
    let ja = LocalizationStore(language: .ja)
    let en = LocalizationStore(language: .en)
    XCTAssertEqual(log.note?.resolve(with: ja), "接続 · MCP 2 件除外")
    XCTAssertEqual(log.note?.resolve(with: en), "Connected · 2 MCP servers excluded")
    let lines = log.bodyBlocks.compactMap { block -> String? in
      guard case .detailLine(let text) = block else { return nil }
      return text.resolve(with: ja)
    }
    XCTAssertEqual(
      Array(lines.suffix(2)),
      ["MCP サーバー「ext-http」を除外（CLI が HTTP 方式に未対応）", "MCP サーバー「missing」を除外（コマンド未検出）"])

    connected.excludedMCPServers = Array(Self.excluded.prefix(1))
    let single = try unwrapLog(
      try XCTUnwrap(
        HarnessStreamEntryMapper.mapCommitted([.connected(connected)], context: context).items
          .first))
    XCTAssertEqual(single.note?.resolve(with: en), "Connected · 1 MCP server excluded")
  }

  func testHandoffBoundaryCarriesMCPExclusions() {
    var entry = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: nil, toKind: .agy, toModel: nil, recentTurnCount: 0,
      changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
      totalResumableChildCount: 0)
    entry.excludedMCPServers = [.init(name: "bad\u{202E}name", reason: .httpUnsupported)]
    let item = HarnessStreamEntryMapper.mapParentHandoff(
      id: "h", entry: entry, context: makeMapperContext(sessions: []))
    XCTAssertEqual(
      item.excludedMCPServers,
      [.init(name: HarnessTextSanitizer.sanitizeTitle("bad\u{202E}name"), reason: .httpUnsupported)]
    )
  }

  /// 除外記録は空なら書かず、欠落した過去の記録は空として読み、空のサーバー名は破損として拒否する。
  func testExclusionRecordsStayBackwardCompatible() throws {
    let connected = HarnessEntry.connected(
      HarnessConnectedEntry(
        resumed: false, agent: "acp", version: "1", role: nil, roleSource: nil,
        systemPromptDelivery: .standard, tools: [], model: nil))
    let plain = try String(data: JSONEncoder().encode(connected), encoding: .utf8)
    XCTAssertFalse(plain?.contains("excludedMCPServers") ?? true)

    var withExclusions = HarnessConnectedEntry(
      resumed: true, agent: "acp", version: "1", role: nil, roleSource: nil,
      systemPromptDelivery: .standard, tools: [], model: nil)
    withExclusions.excludedMCPServers = Self.excluded
    let data = try JSONEncoder().encode(HarnessEntry.connected(withExclusions))
    XCTAssertEqual(
      try JSONDecoder().decode(HarnessEntry.self, from: data), .connected(withExclusions))

    let corrupted = Data(
      (#"{"type":"connected","resumed":false,"agent":"a","version":"1","#
        + #""systemPromptDelivery":"standard","tools":[],"#
        + #""excludedMCPServers":[{"name":"","reason":"command-not-found"}]}"#).utf8)
    XCTAssertThrowsError(try JSONDecoder().decode(HarnessEntry.self, from: corrupted))
  }
}
