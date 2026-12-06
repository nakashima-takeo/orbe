import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `AgentSessionTitleReader` の `claude` JSONL パス解決・優先順位・末尾チャンク段階拡大と
/// 手動名解除（空 `custom-title`）の契約を守る。
///
/// 壊れると何が起きるか。symlink 配下や移動後 worktree の会話名が解決されない、手動改名が後続 `ai-title` へ
/// 降格する、巨大 JSONL の手動名解除時に手前の `ai-title` へ戻らない／誤って未確定へ固着する。
extension AgentSessionTitleReaderTests {
  /// `claude` は symlink 経由 cwd の実パス展開・起動時 cwd・`projects/` 直下 1 階層走査で解決し、
  /// 削除後は `.absent` へ戻って別ディレクトリ再配置も再解決できる。
  func testClaudeResolvesViaRealpathFallbackCwdAndProjectsScanAndClearsOnDelete() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let fm = FileManager.default
    let realProject = TestScratch.caseDir.appendingPathComponent("real/proj_a", isDirectory: true)
    let linkProject = TestScratch.caseDir.appendingPathComponent("link-proj")
    try fm.createDirectory(at: realProject, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: linkProject, withDestinationURL: realProject)

    let resolvedReal = try XCTUnwrap(
      realpath(realProject.path, nil).map { ptr -> String in
        defer { free(ptr) }
        return String(cString: ptr)
      })
    let encodedReal = AgentSessionTitleReader.encodeClaudeProjectDir(resolvedReal)
    let decoy = claudeJSONLURL(roots: roots, dirName: "--decoy", sessionId: "s-1")
    let symlinkNamed = claudeJSONLURL(
      roots: roots, dirName: AgentSessionTitleReader.encodeClaudeProjectDir(linkProject.path),
      sessionId: "s-1")
    let fileByReal = claudeJSONLURL(roots: roots, dirName: encodedReal, sessionId: "s-1")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Decoy\"}\n", to: decoy)
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Via Symlink Name\"}\n", to: symlinkNamed)
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Via Link\"}\n", to: fileByReal)

    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: [linkProject.path]),
      .found("Via Link"), "symlink 経由でも走査・symlink 名より realpath 展開したディレクトリを優先する")
    let freshReader = AgentSessionTitleReader(roots: roots)
    XCTAssertEqual(
      freshReader.lookup(
        command: "claude", sessionId: "s-1", cwdHints: ["/nonexistent/after-cd", linkProject.path]),
      .found("Via Link"), "キャッシュ無しでも 2 番目の起動時 cwd ヒントで解決する")

    // encodeClaudeProjectDir（ASCII [A-Za-z0-9-] 以外を `-` へ置換）を自己参照せず独立期待値で検証する。
    let encodedRule = claudeJSONLURL(
      roots: roots, dirName: "-Users-a-b-proj-1---ok", sessionId: "s-1")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Encoded Rule\"}\n", to: encodedRule)
    XCTAssertEqual(
      AgentSessionTitleReader(roots: roots).lookup(
        command: "claude", sessionId: "s-1", cwdHints: ["/Users/a.b/proj_1/あ-ok"]),
      .found("Encoded Rule"), "非英数字・非ハイフンを `-` 置換したディレクトリへ命中する")

    for url in [decoy, symlinkNamed, encodedRule, fileByReal] { try fm.removeItem(at: url) }
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: [linkProject.path]),
      .absent, "削除されたファイルはキャッシュを残さず .absent に戻る")

    let scanned = claudeJSONLURL(roots: roots, dirName: "-moved-worktree", sessionId: "s-1")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Scanned\"}\n", to: scanned)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: ["/unmatched/path"]),
      .found("Scanned"), "ヒント外でも projects 直下の 1 階層走査で見つける")
  }

  /// `claude` は後続 `ai-title` より `custom-title` を優先し、空文字で種別解除・別 sessionId と破損末尾行を無視・
  /// XML タグは保持しつつ制御文字と Bidi 書式文字を無害化する。
  func testClaudePrefersCustomTitleOverLaterAITitleAndHandlesClearsAndNoise() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "s-1")

    let initial = [
      #"{"type":"custom-title","sessionId":"s-1","customTitle":"  <cmd>\u202EManual\nName\t "}"#,
      #"{"type":"ai-title","sessionId":"s-1","aiTitle":"Auto Name"}"#,
      #"{"type":"custom-title","sessionId":"other","customTitle":"Foreign"}"#,
      #"{"type":"custom-title","sessionId":"s-1","customTitle":"truncated"#,
    ].joined(separator: "\n")
    try writeUTF8(initial, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: ["/proj"]),
      .found("<cmd>Manual Name"), "直後に ai-title が続いても custom-title が勝ち、XML タグを残して無害化される")

    let clearedCustom =
      [
        #"{"type":"custom-title","sessionId":"s-1","customTitle":"Manual"}"#,
        #"{"type":"ai-title","sessionId":"s-1","aiTitle":"Fallback AI"}"#,
        #"{"type":"custom-title","sessionId":"s-1","customTitle":"   "}"#,
      ].joined(separator: "\n") + "\n"
    try writeUTF8(clearedCustom, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: ["/proj"]),
      .found("Fallback AI"), "空の custom-title は手動名を解除して ai-title へ降りる")

    let clearedBoth = clearedCustom + #"{"type":"ai-title","sessionId":"s-1","aiTitle":""}"# + "\n"
    try writeUTF8(clearedBoth, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: ["/proj"]),
      .absent, "両種別が空で解除されれば .absent")
  }

  /// `claude` の末尾チャンク段階拡大: 64KB 超手前のタイトルを拡大取得し、1MB 超手前は `.unavailable`、
  /// チャンク先頭 4KB 境界付近に `ai-title` だけ見える場合も拡大して手前の `custom-title` を救う。
  func testClaudeExpandsTailChunksAndProtectsBoundaryCustomTitle() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)

    let deepURL = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "deep")
    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"Deep AI\"}\n" + paddingBlock(bytes: 80 * 1024),
      to: deepURL)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "deep", cwdHints: ["/proj"]),
      .found("Deep AI"), "64KB 内に無くても 256KB チャンクへ拡大して取得する")

    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"Ancient\"}\n" + paddingBlock(bytes: 1_100 * 1024),
      to: deepURL)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "deep", cwdHints: ["/proj"]),
      .unavailable, "1MB 上限まで未観測なら .absent ではなく .unavailable で既存値を守る")

    // custom-title をチャンク境界を跨ぐ位置へ置き、直後の ai-title だけ先頭 4KB 以内へ残す。
    let customLine = "{\"type\":\"custom-title\",\"customTitle\":\"Boundary Manual\"}\n"
    let aiLine = "{\"type\":\"ai-title\",\"aiTitle\":\"Boundary AI\"}\n"
    let tailFor64K = paddingBlock(bytes: 64 * 1024 - aiLine.utf8.count - 16)
    let split64K = paddingBlock(bytes: 4096) + customLine + aiLine + tailFor64K
    let boundaryURL = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "boundary")
    try writeUTF8(split64K, to: boundaryURL)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "boundary", cwdHints: ["/proj"]),
      .found("Boundary Manual"), "64KB 境界で分断された隣接 custom-title を上位チャンク拡大で拾う")

    let tailFor1M = paddingBlock(bytes: 1024 * 1024 - aiLine.utf8.count - 16)
    let split1M = paddingBlock(bytes: 4096) + customLine + aiLine + tailFor1M
    try writeUTF8(split1M, to: boundaryURL)
    XCTAssertEqual(
      AgentSessionTitleReader(roots: roots).lookup(
        command: "claude", sessionId: "boundary", cwdHints: ["/proj"]),
      .unavailable, "未観測 reader でも 1MB 境界の 4KB マージン内に ai-title のみなら .unavailable")
  }

  /// 一度 `custom-title` を観測したセッションへ 64KB 超の追記＋単独 `ai-title` が来ても `ai-title` へ降格しない。
  func testClaudeDoesNotDemoteObservedCustomTitleOnLaterAIOnlyAppend() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "pinned")

    let base = "{\"type\":\"custom-title\",\"customTitle\":\"Pinned\"}\n"
    try writeUTF8(base, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "pinned", cwdHints: ["/proj"]),
      .found("Pinned"))

    let with80K =
      base + paddingBlock(bytes: 80 * 1024) + "{\"type\":\"ai-title\",\"aiTitle\":\"Later AI\"}\n"
    try writeUTF8(with80K, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "pinned", cwdHints: ["/proj"]),
      .found("Pinned"), "256KB へ拡大して観測済み custom-title を維持する")

    let with1M =
      base + paddingBlock(bytes: 1_100 * 1024)
      + "{\"type\":\"ai-title\",\"aiTitle\":\"Much Later AI\"}\n"
    try writeUTF8(with1M, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "pinned", cwdHints: ["/proj"]),
      .unavailable, "1MB 超でも単独 ai-title へ降格させず .unavailable")
    XCTAssertEqual(
      AgentSessionTitleReader(roots: roots).lookup(
        command: "claude", sessionId: "pinned", cwdHints: ["/proj"]),
      .found("Much Later AI"), "未観測 reader の部分読みでは境界外 ai-title を .found で確定する（肯定対）")

    // 部分読みで非空 custom-title を確定した際も観測登録され、後続の単独 ai-title 追記で降格しない。
    let partialReader = AgentSessionTitleReader(roots: roots)
    let partialURL = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "partial-custom")
    let partialBase =
      paddingBlock(bytes: 1_100 * 1024) + "{\"type\":\"custom-title\",\"customTitle\":\"Tail\"}\n"
    try writeUTF8(partialBase, to: partialURL)
    XCTAssertEqual(
      partialReader.lookup(command: "claude", sessionId: "partial-custom", cwdHints: ["/proj"]),
      .found("Tail"), "1MB 超ファイル末尾の非空 custom-title を部分読みで確定する")
    try writeUTF8(
      partialBase + paddingBlock(bytes: 1_100 * 1024)
        + "{\"type\":\"ai-title\",\"aiTitle\":\"After Tail\"}\n",
      to: partialURL)
    XCTAssertEqual(
      partialReader.lookup(command: "claude", sessionId: "partial-custom", cwdHints: ["/proj"]),
      .unavailable, "部分読みで観測済みの custom-title は後続単独 ai-title へ降格しない")
  }

  /// 部分読みで空 `custom-title`（解除）を観測した場合、`ai-title` 未観測なら上位チャンクへ拡大し、
  /// 同チャンクで `ai-title` 観測済みなら 4KB 余白でも拡大せず即確定（非空 `.found` / 空 `.absent`）する。
  func testClaudePartialEmptyCustomTitleResolvesOrExpandsByAIObservation() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "cleared")
    let clearCustom = "{\"type\":\"custom-title\",\"customTitle\":\"\"}\n"
    let clearAI = "{\"type\":\"ai-title\",\"aiTitle\":\"\"}\n"

    // 64KB 内に ai-title が無ければ 256KB へ拡大して手前の ai-title を拾う。
    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"Earlier AI\"}\n"
        + paddingBlock(bytes: 80 * 1024) + clearCustom,
      to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "cleared", cwdHints: ["/proj"]),
      .found("Earlier AI"), "空 custom-title のみの 64KB チャンクでは上位チャンクの ai-title へ拡大する")

    // 1MB 内に ai-title が無ければ解除済みとして .absent で確定する。
    try writeUTF8(
      "{\"type\":\"ai-title\",\"aiTitle\":\"Ancient AI\"}\n"
        + paddingBlock(bytes: 1_100 * 1024) + clearCustom,
      to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "cleared", cwdHints: ["/proj"]),
      .absent, "1MB 上限まで ai-title 未観測なら空 custom-title 解除を .absent で確定する")

    // 1MB 境界の先頭 4KB 余白内に非空 ai-title があっても、同チャンクに空 custom-title があれば即 .found。
    let nearAI = "{\"type\":\"ai-title\",\"aiTitle\":\"Near AI\"}\n"
    let oldCustom = "{\"type\":\"custom-title\",\"customTitle\":\"Old Manual\"}\n"
    let tail1M = paddingBlock(bytes: 1024 * 1024 - nearAI.utf8.count - clearCustom.utf8.count - 16)
    try writeUTF8(paddingBlock(bytes: 4096) + oldCustom + nearAI + tail1M + clearCustom, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "cleared", cwdHints: ["/proj"]),
      .found("Near AI"), "空 custom-title で過去の手動名は解除済みのため 4KB 余白でも拡大せず確定する")

    // 同チャンクで空 custom-title と空 ai-title の両方を観測すれば 1MB 超でも即 .absent。
    try writeUTF8(
      oldCustom + nearAI + paddingBlock(bytes: 1_100 * 1024) + clearCustom + clearAI, to: url)
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "cleared", cwdHints: ["/proj"]),
      .absent, "両種別が空で解除済みなら上位チャンクへ拡大せず .absent")
  }

  /// 1MB 最終チャンクでの空 `ai-title` 単独解除（拡大・未観測 `.absent`・観測済み `.unavailable`）と、
  /// 空 `custom-title` 確定による観測状態解除を守る。
  func testClaudePartialEmptyAITitleAndCustomClearReset() throws {
    let roots = try makeRoots()
    let url = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "empty-ai")
    let manual = "{\"type\":\"custom-title\",\"customTitle\":\"Manual\"}\n"
    let clearCustom = "{\"type\":\"custom-title\",\"customTitle\":\"\"}\n"
    let clearAI = "{\"type\":\"ai-title\",\"aiTitle\":\"\"}\n"

    // 空 ai-title 単独: 64KB 外・256KB 内に custom-title があれば部分読み拡大で救済する。
    try writeUTF8(
      paddingBlock(bytes: 1_100 * 1024) + manual + paddingBlock(bytes: 80 * 1024) + clearAI,
      to: url)
    XCTAssertEqual(
      AgentSessionTitleReader(roots: roots).lookup(
        command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]),
      .found("Manual"), "空 ai-title のみの 64KB チャンクでは上位チャンクの custom-title へ拡大する")

    // 1MB 到達時の空 ai-title 単独: 未観測なら .absent、過去 custom-title 観測済みなら .unavailable。
    let observed = AgentSessionTitleReader(roots: roots)
    try writeUTF8(manual, to: url)
    XCTAssertEqual(
      observed.lookup(command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]),
      .found("Manual"))
    try writeUTF8(manual + paddingBlock(bytes: 1_100 * 1024) + clearAI, to: url)
    XCTAssertEqual(
      AgentSessionTitleReader(roots: roots).lookup(
        command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]),
      .absent, "custom-title 未観測のまま 1MB 上限で空 ai-title 単独なら .absent で確定する")
    XCTAssertEqual(
      observed.lookup(command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]),
      .unavailable, "過去 custom-title 観測済みの空 ai-title 単独は .unavailable で既存手動名を守る")

    // 1MB 到達時の空 custom-title 確定で観測状態が解除され、後続の単独 ai-title を受理する。
    let afterClear = manual + paddingBlock(bytes: 1_100 * 1024) + clearCustom
    try writeUTF8(afterClear, to: url)
    XCTAssertEqual(
      observed.lookup(command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]), .absent)
    try writeUTF8(
      afterClear + paddingBlock(bytes: 1_100 * 1024)
        + "{\"type\":\"ai-title\",\"aiTitle\":\"Fresh AI\"}\n",
      to: url)
    XCTAssertEqual(
      observed.lookup(command: "claude", sessionId: "empty-ai", cwdHints: ["/proj"]),
      .found("Fresh AI"), "空 custom-title 確定後は観測フラグが外れ単独 ai-title を受理する")
  }
}
