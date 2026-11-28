import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の計測。`ORBE_EDITOR_PERF=1` のときだけ走る（`scripts/perf-editor.sh` が回す）。1MB の Swift の大きな書き換え
/// ——編集の数が diff の上限の近く・上限越え・全行——で、裏の行差分の時間（上限の値の根拠）と、並びを作って面に置く main の
/// 仕事（diff を開く・取り直すとき）を記録し、作業ツリー diff の中の打鍵 1 回の main の仕事を測る。結果は `PERF` で
/// 始まる行に出す。
@MainActor
final class EditorDiffPerfTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
  }

  func testLargeRewrite() throws {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let changing = { (every: Int) in
      lines.enumerated().map { $0 % every == 3 ? $1 + " // changed" : $1 }.joined(separator: "\n")
    }
    let cases = [
      ("1MB edits near the bound", source, changing(9)),
      ("1MB edits over the bound", source, changing(4)),
      ("1MB whole rewrite", source, lines.map { $0 + " // rewritten" }.joined(separator: "\n")),
    ]
    for (label, old, new) in cases {
      let (oldRope, newRope) = (TextRope(old), TextRope(new))
      var started = CACurrentMediaTime()
      let hunks = LineDiff.hunks(old: oldRope, new: newRope, limit: EditorDiff.hunkLimit)
      let background = CACurrentMediaTime() - started
      let gutter = LineDiff.hunks(old: oldRope, new: newRope, limit: LineDiff.gutter)

      let url = try caseFile("\(UUID().uuidString).swift", new)
      let surface = try XCTUnwrap(
        makeMetalTextSurface(style: EditorStyle.make(), omittedLabel: { "\($0)" })
          as? MetalTextSurface)
      let document = EditorDocument(
        url: url, contents: try EditorDocument.read(url), surface: surface,
        registry: LanguageRegistry(queriesRoot: nil))
      let source = RevisionDocument(
        text: old, name: url, registry: LanguageRegistry(queriesRoot: nil))
      surface.viewStateDidChange(size: CGSize(width: 900, height: 700), scale: 2, visible: false)
      surface.setPresentation(DiffStyle.inline, rows: SurfaceRows())
      started = CACurrentMediaTime()
      var rows = DiffRows.inline(hunks, new: DiffRows.Side(newRope))
      rows.source = source
      surface.setRows(rows)
      surface.flush()
      let place = CACurrentMediaTime() - started
      print(
        "PERF diff", label, "lines", oldRope.lineCount, "/", newRope.lineCount, "hunks",
        hunks.count, "(gutter limit", gutter.count, ") background line diff", ms(background),
        "main rows place", ms(place), "insertions", surface.rows.count)
      withExtendedLifetime((document, source)) {}
    }
  }

  /// PR の注記つきの並びを置く 1 回——1MB の Swift の 100 行ごとの書き換え（ハンク数百）に、ハンクの行を印を出せる行にし、
  /// 10 ハンクごとにスレッドを置いた並びを作り（→ `pullRequestNotes`）、PR の diff の構成の面に置く main の仕事を記録する。
  /// 1 回目（絵の差し込みを初めて問う）の値と、同じ並びに新しいコメントの欄を 1 つ足して置き直す 5 回の中央値を出す。
  func testPlacingPullRequestRows() throws {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let new = lines.enumerated().map { $0 % 100 == 3 ? $1 + " // changed" : $1 }
      .joined(separator: "\n")
    let (oldRope, newRope) = (TextRope(source), TextRope(new))
    let hunks = LineDiff.hunks(old: oldRope, new: newRope, limit: EditorDiff.hunkLimit)
    let url = try caseFile("\(UUID().uuidString).swift", new)
    let surface = try XCTUnwrap(
      makeMetalTextSurface(style: EditorStyle.make(), omittedLabel: { "\($0)" })
        as? MetalTextSurface)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: nil))
    let revision = RevisionDocument(
      text: source, name: url, registry: LanguageRegistry(queriesRoot: nil))
    surface.viewStateDidChange(size: CGSize(width: 900, height: 700), scale: 2, visible: false)
    surface.setPresentation(DiffStyle.pullRequestInline, rows: SurfaceRows())
    let place = { (notes: DiffRows.Notes) -> Double in
      let started = CACurrentMediaTime()
      var rows = DiffRows.inline(hunks, new: DiffRows.Side(newRope), notes: notes)
      rows.source = revision
      surface.setRows(rows)
      surface.flush()
      return CACurrentMediaTime() - started
    }
    var notes = Self.pullRequestNotes(hunks, lines: (oldRope.lineCount, newRope.lineCount))
    let threads = notes.zones.count
    let first = place(notes)
    var again: [Double] = []
    for k in 0..<5 {
      notes.zones.append(
        DiffRows.Zone(
          version: .new, line: hunks[k * 3].newLines.lowerBound,
          zone: PrCommentZone(
            subject: .draft(k), lines: .at(.new, hunks[k * 3].newLines.lowerBound + 1),
            fieldID: "draft:\(k)")))
      again.append(place(notes))
    }
    print(
      "PERF diff pr rows place hunks", hunks.count, "threads", threads,
      "first", ms(first), "again median", ms(again.sorted()[again.count / 2]), "insertions",
      surface.rows.count)
    withExtendedLifetime((document, revision)) {}
  }

  /// 作業ツリー diff の中の打鍵 1 回の main の仕事——キーの出来事を受けてから、面の編集係・文書と、diff を含む Orbe の
  /// 配り先が戻るまでの main のスレッドの CPU 時間。1MB の Swift で、変更が数十か所の普通の diff と、編集の数が上限に近い
  /// diff を、インラインと並列で、変えていない行に字と Enter（行の数を変える）を打って測る。1 行が数千字の日本語の段落の
  /// diff は、インラインで、変えた段落（折り返した追加の行）の途中と、段落の半分を変えた diff（長い削除行が並ぶ）の変えて
  /// いない段落に打つ。上限に近い diff は記録し、ほかは p99 1ms 以下。プロセスで最初の 1 打鍵（入力の仕組みの初期化を
  /// 含む）は数えないので、測る前に別の文書で打つ。開いた文書の最初の打鍵は、未保存への切り替わり（セッションの知らせから面の組み直しまで）を 1 回だけ含み、
  /// ほかの部分も 2 打鍵目以降の 2〜5 倍かかって 0.38〜3ms になる（2 打鍵目以降は普通の diff で 1ms 未満）ので、
  /// `diff keystroke-main` から外して（関門も、上限に近い diff の記録も、外した後の値で見る）参考に別に出す。
  func testTypingInAWorkingTreeDiff() throws {
    let warm = try openEditor("warm\n")
    warm.document.surface.responder.keyDown(with: .key("/", []))
    warm.window.orderOut(nil)
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let changing = { (every: Int) in
      lines.enumerated().map { $0 % every == 3 ? $1 + " // changed" : $1 }.joined(separator: "\n")
    }
    let paragraphs = Self.paragraphs(length: 5_000, bytes: 400_000)
    let repo = try TempGitRepo()
    try repo.write("big.swift", source)
    try repo.write("big.md", paragraphs)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    let both: [EditorDiff.Mode] = [.inline, .side]
    let cases = [
      TypingCase("1MB diff tens of changes", "big.swift", changing(1000), modes: both),
      TypingCase(
        "1MB diff edits near the bound", "big.swift", changing(9), modes: both, gated: false),
      TypingCase(
        "long-line markdown diff in a changed line", "big.md",
        Self.changingParagraphs(paragraphs, every: 10), target: .changed),
      TypingCase(
        "long-line markdown diff with many removed lines", "big.md",
        Self.changingParagraphs(paragraphs, every: 2)),
    ]
    for item in cases {
      try repo.write(item.file, item.working)
      for mode in item.modes {
        let name = "\(item.label) \(mode)"
        let cpu = try typeInWorkingTreeDiff(
          repo, file: item.file, target: item.target, mode: mode, name)
        let steady = Array(cpu.dropFirst())
        print("PERF", name, "diff first-keystroke-main (参考)", String(format: "%.3f", cpu[0]))
        reportPerf(name, "diff keystroke-main", steady, digits: 3)
        guard item.gated else { continue }
        let sorted = steady.sorted()
        XCTAssertLessThanOrEqual(
          sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))], 1,
          "\(name): 打鍵 1 回の main のスレッドの CPU 時間の p99")
      }
    }
  }

  /// 打鍵の場面 1 つ——名前・ファイル・作業ツリーの本文・打つ行・見せ方・関門にかけるか。
  struct TypingCase {
    let label: String
    let file: String
    let working: String
    let target: Target
    let modes: [EditorDiff.Mode]
    let gated: Bool

    init(
      _ label: String, _ file: String, _ working: String, target: Target = .unchanged,
      modes: [EditorDiff.Mode] = [.inline], gated: Bool = true
    ) {
      self.label = label
      self.file = file
      self.working = working
      self.target = target
      self.modes = modes
      self.gated = gated
    }
  }

  /// 打つ行——変えていない行の頭から 4 字か、変えた行（追加の行）の真ん中。
  enum Target {
    case unchanged
    case changed
  }

  /// `repo` のファイル `file` の作業ツリー diff を見せ方 `mode` で開き、`target` の行に字と Enter を打って、打鍵ごとの main の
  /// スレッドの CPU 時間（ms）を返す。後の計測に裏の仕事を残さない——文書が追いついてから diff を閉じ、pane を窓から外して
  /// 根のサービス（監視と git）を放す。
  private func typeInWorkingTreeDiff(
    _ repo: TempGitRepo, file: String, target: Target, mode: EditorDiff.Mode, _ name: String
  ) throws -> [Double] {
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = TerminalTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries))
    // 左の列を開いた窓で、本体の幅が並列の境の値より狭い（インライン）・広い（並列）。
    let window = mountEditor(tab, width: mode == .side ? 1400 : 1200, height: 800)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    let key = EditorDiff.Key(root: repo.root, path: file, kind: .workingTree)
    defer {
      tab.group.editor.closeDiff(on: .changes)
      window.orderOut(nil)
      window.contentView = nil
    }
    let diff = try tab.group.editor.openDiff(key)
    pumpMain(
      until: { diff.content == .ready && diff.placement == .placed }, timeout: 60,
      "\(name): 並びが出る")
    let document = try XCTUnwrap(diff.document)
    XCTAssertTrue(pumpUntilCaughtUp(document))
    let surface = document.surface
    window.makeFirstResponder(surface.responder)
    let text = document.text
    var row = text.lineCount / 3 + 1
    let changed = { (row: Int) in document.hunks.contains { $0.newLines.contains(row) } }
    let blank = { (row: Int) in text.contentRange(ofRow: row).length == 0 }
    while changed(row) != (target == .changed) || blank(row) { row += 1 }
    let caret =
      text.lineStart(row) + (target == .changed ? text.contentRange(ofRow: row).length / 2 : 4)
    surface.selectedRange = NSRange(location: caret, length: 0)
    surface.reveal(NSRange(location: caret, length: 0), policy: .center)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    var cpu: [Double] = []
    for key in Array("let value = compute(offset) ok").map(String.init) + ["\r", "x", "\r"] {
      let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
      surface.responder.keyDown(with: .key(key, []))
      cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    XCTAssertTrue(pumpUntilCaughtUp(document))
    return cpu
  }

  private func ms(_ seconds: Double) -> String { String(format: "%.1fms", seconds * 1000) }

  // MARK: - PR の注記（製品のコメントの層が渡す形）

  /// ハンク `hunks` の前後 3 行までをコメントできる行のまとまりにし、10 ハンクごとに、ハンクの新しい側の最初の行にスレッドを
  /// 置く注記（20 ハンクごとのスレッドは、その 2 行上からの範囲のスレッド）。
  static func pullRequestNotes(_ hunks: [LineHunk], lines: (old: Int, new: Int)) -> DiffRows.Notes {
    var notes = DiffRows.Notes()
    let widen = { (range: Range<Int>, count: Int) in
      max(0, range.lowerBound - 3)..<min(count, range.upperBound + 3)
    }
    let old = merged(hunks.map { widen($0.oldLines, lines.old) })
    let new = merged(hunks.map { widen($0.newLines, lines.new) })
    notes.commentable = DiffRows.CommentHunks(
      items: zip(old, new).map { DiffRows.CommentHunk(old: $0, new: $1) })
    for (index, hunk) in hunks.enumerated() where index % 10 == 0 {
      let line = hunk.newLines.lowerBound
      let thread = GitHubPullRequestReview.Thread(
        id: "thread-\(index)", path: "big.swift", lines: .at(.new, line + 1), isResolved: false,
        canReply: true, canResolve: true, canUnresolve: false,
        comments: [
          GitHubPullRequestReview.Comment(
            id: "comment-\(index)", author: "octocat", body: "スレッド \(index) の本文。",
            createdAt: Date(timeIntervalSince1970: 0), isPending: false)
        ])
      notes.zones.append(
        DiffRows.Zone(
          version: .new, line: line,
          zone: PrCommentZone(
            subject: .thread(thread), lines: .at(.new, line + 1), fieldID: "thread:\(thread.id)")))
      let range = DiffLineRange(
        start: index % 20 == 0 ? DiffLine(version: .new, line: max(0, line - 2)) : nil,
        end: DiffLine(version: .new, line: line))
      notes.overrides.append(.init(range: range, kind: .thread))
    }
    return notes
  }

  /// 昇順の区間の列の、重なり・接する区間をまとめた列。
  private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var result: [Range<Int>] = []
    for range in ranges where !range.isEmpty {
      if let last = result.last, last.upperBound >= range.lowerBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
    }
    return result
  }
}

/// diff を開くまでの計測と、長い行の日本語の段落の本文。
extension EditorDiffPerfTests {
  /// 作業ツリー diff を開いてから、最初の変更区間が見える位置に決まり（`placement` が `placed`）、その並びを出し終えるまでの
  /// main のスレッドの CPU 時間（壁時計は参考）。本文は 1MB の Swift の変更が数十か所の diff・1 行が数千字の日本語の段落の
  /// diff・消した 1MB の Swift の 3 つで、インラインで 3 回ずつ開く。記録して、基準と比べる。
  func testOpeningAWorkingTreeDiff() throws {
    let source = EditorTypingPerfTests.swiftSource(bytes: 1_000_000)
    let lines = source.components(separatedBy: "\n")
    let paragraphs = Self.paragraphs(length: 5_000, bytes: 400_000)
    let repo = try TempGitRepo()
    try repo.write("big.swift", source)
    try repo.write("big.md", paragraphs)
    try repo.write("gone.swift", source)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "big"]).isSuccess)
    try repo.write(
      "big.swift",
      lines.enumerated().map { $0 % 1000 == 3 ? $1 + " // changed" : $1 }.joined(separator: "\n"))
    try repo.write("big.md", Self.changingParagraphs(paragraphs, every: 10))
    try FileManager.default.removeItem(at: repo.url("gone.swift"))
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let tab = TerminalTab.alone(
      cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: queries))
    let window = mountEditor(tab, width: 1200, height: 800)
    tab.group.view.editor.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }
    for (label, path) in [
      ("1MB diff tens of changes", "big.swift"), ("long-line markdown diff", "big.md"),
      ("1MB deleted file diff", "gone.swift"),
    ] {
      var cpu: [Double] = []
      var wall: [Double] = []
      for _ in 0..<3 {
        let key = EditorDiff.Key(root: repo.root, path: path, kind: .workingTree)
        let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
        let diff = try tab.group.editor.openDiff(key)
        pumpMain(
          until: { diff.content == .ready && diff.placement == .placed }, timeout: 60,
          "\(label): 並びが出る")
        (diff.newSurface as? MetalTextSurface)?.flush()
        cpu.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e6)
        wall.append((CACurrentMediaTime() - began.1) * 1000)
        if let document = diff.document { XCTAssertTrue(pumpUntilCaughtUp(document)) }
        tab.group.editor.closeDiff(on: .changes)
      }
      print(
        "PERF diff open", label, "main CPU ms", cpu.map { String(format: "%.1f", $0) },
        "median", String(format: "%.1f", cpu.sorted()[1]), "/ wall ms (参考)",
        wall.map { String(format: "%.1f", $0) })
    }
  }

  /// 1 行がおよそ `length` 字の日本語と英数字の段落と空の行を交互に、`bytes` を超えるまで並べた本文（段落ごとに中身を変える）。
  static func paragraphs(length: Int, bytes: Int) -> String {
    let phrases = [
      "テキスト面は、行ごとの折り返しを縦の並びに載せる。", "The wrap width is the text area minus one cell. ",
      "続きの段は、行頭の空白の幅だけ字下げする。", "句読点と閉じ括弧は段の頭に来ない。",
      "`LineWrap` は字ごとの幅を足して段を分ける。", "削除行も、本文と同じ幅で段に分ける。",
    ]
    var text = ""
    var row = 0
    while text.utf8.count < bytes {
      var line = "\(row). "
      var k = row
      while line.count < length {
        line += phrases[k % phrases.count]
        k = (k * 31 + 7) % 1_000_003
      }
      text += line + "\n\n"
      row += 1
    }
    return text
  }

  /// 本文 `text`（→ `paragraphs`）の段落のうち `every` 個に 1 個の、真ん中に語を足した本文。
  static func changingParagraphs(_ text: String, every: Int) -> String {
    text.components(separatedBy: "\n").enumerated().map { index, line in
      guard index % 2 == 0, (index / 2) % every == 1 else { return line }
      let middle = line.index(line.startIndex, offsetBy: line.count / 2)
      return line[..<middle] + "（変えた所）" + line[middle...]
    }.joined(separator: "\n")
  }
}
