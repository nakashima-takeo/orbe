import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff の計測。`ORBE_EDITOR_PERF=1` のときだけ走る（`scripts/perf-editor.sh` が回す）。大きな書き換え——1MB の Swift で
/// 編集の数が diff の上限の近く・上限越え・全行の 3 つと、変わった行の字数が対を求める上限の近くの 2 つ——で、裏の比べ
/// 1 回の時間（上限の値の根拠）と、取り直した並びを作って、並びの在る面（インラインの 1 面と並列の 2 面）に置き直す main の
/// 仕事を記録し、作業ツリー diff の中の打鍵 1 回の main の仕事を測る。diff を開く 1 回は `testOpeningAWorkingTreeDiff`、
/// 裏の結果を受け取る 1 回は `testReceivingResultsInASideBySideDiff` が測り、並列の diff の打鍵・開く 1 回・見せ方や画面が
/// 替わる 1 回は `EditorDiffPerfTests+Side*.swift` が測る。結果は `PERF` で始まる行に出す。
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
    let longLines = Self.rewrittenCharacters(lines: 450, length: 555)
    let manyLines = Self.rewrittenCharacters(lines: 4_900, length: 51)
    let cases = [
      ("500k characters in long lines", longLines.old, longLines.new),
      ("500k characters in many lines", manyLines.old, manyLines.new),
      ("1MB edits near the bound", source, changing(9)),
      ("1MB edits over the bound", source, changing(4)),
      ("1MB whole rewrite", source, lines.map { $0 + " // rewritten" }.joined(separator: "\n")),
    ]
    for (label, old, new) in cases {
      let (oldRope, newRope) = (TextRope(old), TextRope(new))
      var started = CACurrentMediaTime()
      let comparison = LineComparison(old: oldRope, new: newRope, for: .diff)
      let background = CACurrentMediaTime() - started
      started = CACurrentMediaTime()
      let hunks = LineDiff.hunks(old: oldRope, new: newRope, limit: LineDiff.diff)
      let lineDiff = CACurrentMediaTime() - started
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
      surface.viewStateDidChange(size: CGSize(width: 900, height: 700), scale: 2)
      let rows = { (hunks: [LineHunk]) -> SurfaceRows in
        var rows = DiffRows.inline(hunks, new: DiffRows.Side(newRope))
        rows.sources = [source]
        return rows
      }
      // 取り直す前の並び（区間の一部が違う並び）を、開くときと同じく構成と一緒に置いておく。
      SurfaceLook(presentation: DiffStyle.inline, rows: rows(Self.earlierHunks(hunks)))
        .apply(to: surface)
      document.comparisonPurpose = .diff
      surface.flush()
      started = CACurrentMediaTime()
      surface.setPresentation(DiffStyle.inline, rows: rows(hunks))
      surface.flush()
      let place = CACurrentMediaTime() - started
      print(
        "PERF diff", label, "lines", oldRope.lineCount, "/", newRope.lineCount, "hunks",
        hunks.count, "(gutter limit", gutter.count, ") pairs", comparison.pairs.entries.count,
        "background comparison", ms(background), "(pairs and characters",
        ms(background - lineDiff), ") main rows place", ms(place), "insertions", surface.rows.count)
      withExtendedLifetime((document, source)) {}
      try placeSideRows(label, old: old, new: new, hunks: hunks)
    }
  }

  /// 並列の 2 面（古い側の版の文書の左と、文書の右。並びの左右の面の区画に載せる）に、取り直す前の並びを構成と一緒に
  /// 置いておき、取り直した並び（区間 `hunks`）を 2 面に置き直して出す main の時間を記録する。
  private func placeSideRows(_ label: String, old: String, new: String, hunks: [LineHunk]) throws {
    let url = try caseFile("\(UUID().uuidString).swift", new)
    let registry = LanguageRegistry(queriesRoot: nil)
    let style = EditorStyle.make()
    let right = try XCTUnwrap(
      makeMetalTextSurface(style: style, omittedLabel: { "\($0)" }) as? MetalTextSurface)
    let left = try XCTUnwrap(
      makeMetalTextSurface(style: style, omittedLabel: { "\($0)" }) as? MetalTextSurface)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: right, registry: registry)
    let revision = RevisionDocument(text: old, name: url, registry: registry)
    revision.attach(left)
    let sides = (old: DiffRows.Side(TextRope(old)), new: DiffRows.Side(document.text))
    for surface in [left, right] {
      surface.viewStateDidChange(size: CGSize(width: 568, height: 700), scale: 2)
    }
    let earlier = DiffRows.side(Self.earlierHunks(hunks), old: sides.old, new: sides.new)
    SurfaceLook(presentation: DiffStyle.side, rows: earlier.left).apply(to: left)
    SurfaceLook(presentation: DiffStyle.side, rows: earlier.right).apply(to: right)
    document.comparisonPurpose = .diff
    let stack = try XCTUnwrap(
      makeMetalSurfaceStack(style: style, overview: .thumbs) as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 568 * 2 + 1, height: 700), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left, right: right))],
      layout: StackLayout(leftWidth: 568))
    left.flush()
    right.flush()
    let started = CACurrentMediaTime()
    let rows = DiffRows.side(hunks, old: sides.old, new: sides.new)
    transactMetalTextSurfaces {
      left.setPresentation(DiffStyle.side, rows: rows.left)
      right.setPresentation(DiffStyle.side, rows: rows.right)
    }
    left.flush()
    right.flush()
    let place = CACurrentMediaTime() - started
    print(
      "PERF diff", label, "side main rows place", ms(place), "insertions", left.rows.count, "/",
      right.rows.count)
    withExtendedLifetime((document, revision, stack)) {}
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
    let hunks = LineDiff.hunks(old: oldRope, new: newRope, limit: LineDiff.diff)
    let url = try caseFile("\(UUID().uuidString).swift", new)
    let surface = try XCTUnwrap(
      makeMetalTextSurface(style: EditorStyle.make(), omittedLabel: { "\($0)" })
        as? MetalTextSurface)
    let document = EditorDocument(
      url: url, contents: try EditorDocument.read(url), surface: surface,
      registry: LanguageRegistry(queriesRoot: nil))
    let revision = RevisionDocument(
      text: source, name: url, registry: LanguageRegistry(queriesRoot: nil))
    surface.viewStateDidChange(size: CGSize(width: 900, height: 700), scale: 2)
    surface.setPresentation(DiffStyle.pullRequestInline, rows: SurfaceRows())
    let place = { (notes: DiffRows.Notes) -> Double in
      let started = CACurrentMediaTime()
      var rows = DiffRows.inline(hunks, new: DiffRows.Side(newRope), notes: notes)
      rows.sources = [revision]
      surface.setPresentation(DiffStyle.pullRequestInline, rows: rows)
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
    warm.document.surface.placeView.keyDown(with: .key("/", []))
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
        let target = item.target
        let cpu = try typeInWorkingTreeDiff(
          repo, file: item.file, mode: mode,
          Strokes(place: { Self.caret(in: $0, target: target) }, keys: Self.typingKeys), name)
        reportKeystrokes(name, cpu, gated: item.gated)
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

/// diff を開くまでの計測。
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
    let (tab, window) = diffWindow(repo, width: 1200)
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
}
