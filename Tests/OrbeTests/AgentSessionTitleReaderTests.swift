import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `AgentSessionTitleReader` が `claude` / `codex` / `agy` のローカル記録を読み取り専用で解決し、
/// 3 値（`.found` / `.absent` / `.unavailable`）へ振り分ける契約を守る。
///
/// 壊れると何が起きるか。タブバーや `list_tabs` に会話名が表示されずフォルダ名のままになる、
/// `claude` の手動改名が自動生成名へ降格する、日本語の `agy` 会話名が文字化けまたは欠落する、
/// 書き込み途中の破損で表示名がチラついて消える、あるいは不正な `sessionId` で範囲外のファイルを読む。
final class AgentSessionTitleReaderTests: OrbeTestCase {
  private func makeRoots(_ name: String = "roots") throws -> AgentSessionTitleReader.Roots {
    let base = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    let claude = base.appendingPathComponent("claude-projects", isDirectory: true)
    let codex = base.appendingPathComponent("codex-session-index.jsonl")
    let agy = base.appendingPathComponent("agy-annotations", isDirectory: true)
    try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: agy, withIntermediateDirectories: true)
    return AgentSessionTitleReader.Roots(
      claudeProjectsDir: claude, codexSessionIndexURL: codex, agyAnnotationsDir: agy)
  }

  private func writeUTF8(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
  }

  private func claudeJSONLURL(
    roots: AgentSessionTitleReader.Roots, dirName: String, sessionId: String
  ) -> URL {
    roots.claudeProjectsDir
      .appendingPathComponent(dirName, isDirectory: true)
      .appendingPathComponent("\(sessionId).jsonl")
  }

  private func paddingBlock(bytes: Int) -> String {
    let line = "{\"type\":\"user\",\"text\":\"" + String(repeating: "x", count: 960) + "\"}\n"
    let lineBytes = line.utf8.count
    let count = max(0, bytes / lineBytes)
    var text = String(repeating: line, count: count)
    let remainder = bytes - text.utf8.count
    if remainder >= 3 {
      text += "{" + String(repeating: " ", count: remainder - 3) + "}\n"
    }
    return text
  }

  // MARK: - 入力境界（未対応 CLI・不正 sessionId）

  /// 未対応 CLI や相対パス要素・区切り文字を含む `sessionId` は、該当ファイルが実在しても `.absent` を返す。
  func testUnsupportedCommandAndUnsafeSessionIdReturnAbsentEvenIfFileExists() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    try writeUTF8(
      "title: \"escaped\"\n", to: roots.agyAnnotationsDir.appendingPathComponent("..pbtxt"))
    let parentEscape = roots.agyAnnotationsDir.deletingLastPathComponent()
      .appendingPathComponent("escape.pbtxt")
    try writeUTF8("title: \"secret\"\n", to: parentEscape)
    try writeUTF8(
      "{\"id\":\"..\",\"thread_name\":\"bad\"}\n{\"id\":\"valid\",\"thread_name\":\"ok\"}\n",
      to: roots.codexSessionIndexURL)

    XCTAssertEqual(reader.lookup(command: "unknown", sessionId: "valid"), .absent)
    for badId in ["", ".", "..", "../escape", "a/b", "a b", "id:1"] {
      XCTAssertEqual(reader.lookup(command: "agy", sessionId: badId), .absent, "agy: \(badId)")
      XCTAssertEqual(reader.lookup(command: "codex", sessionId: badId), .absent, "codex: \(badId)")
      XCTAssertEqual(
        reader.lookup(command: "claude", sessionId: badId, cwdHints: ["/tmp"]), .absent,
        "claude: \(badId)")
    }
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "valid"), .found("ok"))
  }

  // MARK: - claude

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
    let fileByReal = claudeJSONLURL(roots: roots, dirName: encodedReal, sessionId: "s-1")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"Via Link\"}\n", to: fileByReal)

    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-1", cwdHints: [linkProject.path]),
      .found("Via Link"), "symlink 経由でも realpath 展開したディレクトリへ命中する")
    XCTAssertEqual(
      reader.lookup(
        command: "claude", sessionId: "s-1", cwdHints: ["/nonexistent/after-cd", linkProject.path]),
      .found("Via Link"), "cd 後でも 2 番目の起動時 cwd ヒントで解決する")

    try fm.removeItem(at: fileByReal)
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
      reader.lookup(command: "claude", sessionId: "boundary", cwdHints: ["/proj"]),
      .unavailable, "1MB 境界でも 4KB マージン内に ai-title のみなら降格させず .unavailable")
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
  }

  // MARK: - codex

  /// `codex` の `session_index.jsonl` は同一 id の最終行を採用し、空解除・壊れた行無視・CRLF・
  /// 不在 `.absent`・16MB 超および非通常ファイル `.unavailable` を守る。
  func testCodexUsesLastEntryHandlesClearsMalformedLinesAndBounds() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .absent, "ファイル不在は .absent")

    let content = [
      #"{"id":"c-1","thread_name":"initial excerpt"}"#,
      #"not valid json"#,
      #"{"id":"c-2","thread_name":"Keep"}"#,
      #"{"id":"c-1","thread_name":"AI\tSummary\u202E"}"#,
      #"{"id":"c-3","thread_name":"temp"}"#,
      #"{"id":"c-3","thread_name":"\u202E   "}"#,
      #"{"id":"c-1","thread_name":"partial-write"#,
    ].joined(separator: "\r\n")
    try writeUTF8(content, to: roots.codexSessionIndexURL)

    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .found("AI Summary"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-2"), .found("Keep"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-3"), .absent, "無害化後空なら解除")

    // 16MB 安全上限超過（スパースファイルで高速に検証）。
    let fd = open(roots.codexSessionIndexURL.path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
    XCTAssertGreaterThanOrEqual(fd, 0)
    XCTAssertEqual(ftruncate(fd, off_t(AgentSessionTitleReader.maxCodexIndexBytes + 1)), 0)
    close(fd)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .unavailable)

    try FileManager.default.removeItem(at: roots.codexSessionIndexURL)
    try FileManager.default.createDirectory(
      at: roots.codexSessionIndexURL, withIntermediateDirectories: true)
    XCTAssertEqual(
      reader.lookup(command: "codex", sessionId: "c-1"), .unavailable, "ディレクトリは .unavailable")
  }

  // MARK: - agy

  /// `agy` の `.pbtxt` はネスト外の最終 `title` だけを復元し、コメント・隣接文字列連結・
  /// 8 進 UTF-8 バイト列（日本語）・16 進・サロゲートペア・32 bit Unicode エスケープを扱う。
  func testAgyParsesTopLevelTitleEscapesAndIgnoresNestedTitles() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = roots.agyAnnotationsDir.appendingPathComponent("a-1.pbtxt")

    // "会話" の UTF-8 8 進表現: \344\274\232\350\251\261
    let pbtxt = """
      # 先頭コメント
      plan_execute: true
      title: "old"
      nested { title: "ignored-brace" # }
        sub < title: "ignored-angle" >
      }
      items: [{ title: "ignored-list" }]
      [pkg.ext]: "meta"
      title: '\\344\\274\\232\\350\\251\\261' # 隣接連結の途中コメント
             " \\x41\\uD83D\\uDE00\\U00000021\\t\\"ok\\""
      """
    try writeUTF8(pbtxt, to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .found("会話 A😀! \"ok\""))

    try writeUTF8("plan_execute: true\n", to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .absent, "title 欠落は .absent")

    try writeUTF8("title: \"  \\n\\t \"\n", to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .absent, "無害化後空は .absent")
  }

  /// `agy` の構文異常・不正 UTF-8・64KB 超は `.unavailable` を返し、同一 `FileStamp` でもキャッシュしない。
  func testAgyReturnsUnavailableForMalformedOrOversizedAndDoesNotCacheUnavailable() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = roots.agyAnnotationsDir.appendingPathComponent("a-err.pbtxt")

    let malformedInputs = [
      #"title: "unterminated"#,
      #"nested { title: "x""#,
      #"title: "\q""#,
      #"title: "\400""#,
      #"title: "\uD83D""#,
      #"title: "\xff\xfe""#,
      "title:",
    ]
    for sample in malformedInputs {
      try writeUTF8(sample, to: url)
      XCTAssertEqual(
        reader.lookup(command: "agy", sessionId: "a-err"), .unavailable, "構文異常: \(sample)")
    }

    // 同一 inode・同一サイズ・同一 mtime で破損→正常へ修復し、.unavailable が非キャッシュであることを確かめる。
    let broken = #"title: "broken"#
    let fixed = #"title: "fixed""#
    XCTAssertEqual(broken.utf8.count, fixed.utf8.count)
    try writeUTF8(broken, to: url)
    var st = stat()
    XCTAssertEqual(stat(url.path, &st), 0)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-err"), .unavailable)

    let fd = open(url.path, O_WRONLY | O_TRUNC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    _ = fixed.withCString { Darwin.write(fd, $0, fixed.utf8.count) }
    var times = [st.st_atimespec, st.st_mtimespec]
    XCTAssertEqual(futimens(fd, &times), 0)
    close(fd)
    XCTAssertEqual(
      reader.lookup(command: "agy", sessionId: "a-err"), .found("fixed"),
      ".unavailable はキャッシュされず同一 FileStamp の修復後すぐ .found を返す")

    let oversized =
      "title: \"" + String(repeating: "a", count: AgentSessionTitleReader.maxAgyAnnotationBytes)
      + "\""
    try writeUTF8(oversized, to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-err"), .unavailable)
  }

  // MARK: - 権限エラー退避

  /// 読取権限が無いファイルは 3 CLI とも `.unavailable` へ退避し、権限復帰後に `.found` へ戻る。
  func testPermissionDeniedReturnsUnavailableAcrossAllCLIsAndRecovers() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let claudeURL = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "s-perm")
    let agyURL = roots.agyAnnotationsDir.appendingPathComponent("a-perm.pbtxt")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"C\"}\n", to: claudeURL)
    try writeUTF8("{\"id\":\"x-perm\",\"thread_name\":\"X\"}\n", to: roots.codexSessionIndexURL)
    try writeUTF8("title: \"A\"\n", to: agyURL)

    let targets = [claudeURL.path, roots.codexSessionIndexURL.path, agyURL.path]
    for path in targets { XCTAssertEqual(chmod(path, 0), 0) }
    defer { for path in targets { _ = chmod(path, 0o644) } }

    let probe = open(agyURL.path, O_RDONLY)
    if probe >= 0 {
      close(probe)
      throw XCTSkip("特権ユーザー環境では chmod 000 でも読取可能")
    }

    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-perm", cwdHints: ["/proj"]), .unavailable)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "x-perm"), .unavailable)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-perm"), .unavailable)

    for path in targets { XCTAssertEqual(chmod(path, 0o644), 0) }
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-perm", cwdHints: ["/proj"]), .found("C"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "x-perm"), .found("X"))
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-perm"), .found("A"))
  }
}
