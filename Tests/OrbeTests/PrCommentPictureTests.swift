import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class PrCommentPictureTests: OrbeTestCase {
  func comment(_ id: String, pending: Bool) -> GitHubPullRequestReview.Comment {
    .init(
      id: id, author: "a-rather-long-login-name", body: "本文の先頭の 1 行。本文の先頭の 1 行。",
      createdAt: Date(timeIntervalSince1970: 100), isPending: pending, canEdit: true,
      canDelete: true)
  }

  func zone(_ comments: [GitHubPullRequestReview.Comment]) -> PrCommentZone {
    let lines = GitHubLineRange(
      start: GitHubLine(side: .new, line: 146), end: GitHubLine(side: .new, line: 147))
    return PrCommentZone(
      subject: .thread(
        GitHubPullRequestReview.Thread(
          id: "T", path: "a.txt", lines: lines, isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false, comments: comments)), lines: lines,
      fieldID: "thread:T")
  }

  private func assertEditAndDeleteAreClear(
    _ picture: ZonePicture, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    var buttons: [(control: PrCommentControl, frame: CGRect)] = []
    var texts: [(string: String, extent: CGRect)] = []
    for (origin, layer) in picture.layers {
      for element in layer.elements {
        switch element {
        case .button(let button):
          guard let control = button.id.base as? PrCommentControl else { continue }
          buttons.append((control, button.frame.offsetBy(dx: origin.x, dy: origin.y)))
        case .text(let text):
          texts.append(
            (
              text.runs.map(\.string).joined(),
              CGRect(
                x: origin.x + text.origin.x, y: origin.y + text.origin.y,
                width: ZoneTextLayout.width(text.runs), height: 0)
            ))
        default: continue
        }
      }
    }
    let guarded = buttons.filter {
      switch $0.control {
      case .edit, .delete: true
      default: false
      }
    }
    XCTAssertFalse(guarded.isEmpty, "前提: 「編集」か「削除」が出ている（\(message)）", file: file, line: line)
    let labels = Set(
      [L10nKey.editorPrCommentEdit, .editorPrCommentDelete].map { L10n.string($0, .ja) })
    for button in guarded {
      for other in buttons where other.control != button.control {
        XCTAssertFalse(
          other.frame.intersects(button.frame),
          "\(other.control) が \(button.control) に重なる（\(message)）", file: file, line: line)
      }
      for text in texts where !labels.contains(text.string) {
        let overlaps =
          button.frame.minY <= text.extent.minY && text.extent.minY <= button.frame.maxY
          && text.extent.minX < button.frame.maxX && button.frame.minX < text.extent.maxX
        XCTAssertFalse(
          overlaps, "「\(text.string)」が \(button.control) に掛かる（\(message)）", file: file,
          line: line)
      }
    }
  }

  func testEditAndDeleteStayClearOfTheLeftSideAtNarrowWidths() {
    for width: CGFloat in [200, 254, 280, 320, 400, 900] {
      let thread = zone([comment("own", pending: true), comment("sent", pending: false)])
      thread.language = .ja
      assertEditAndDeleteAreClear(thread.picture(width: width), "コメントの行・幅 \(width)")
    }
  }

  func buttons(of picture: ZonePicture) -> [PrCommentControl: CGRect] {
    var buttons: [PrCommentControl: CGRect] = [:]
    for (origin, layer) in picture.layers {
      for case .button(let button) in layer.elements {
        guard let control = button.id.base as? PrCommentControl else { continue }
        buttons[control] = button.frame.offsetBy(dx: origin.x, dy: origin.y)
      }
    }
    return buttons
  }

  struct Label: Equatable {
    let string: String
    let origin: CGPoint
    let width: CGFloat
  }

  func texts(of picture: ZonePicture) -> [Label] {
    picture.layers.flatMap { placed in
      placed.layer.elements.compactMap { element -> Label? in
        guard case .text(let text) = element else { return nil }
        return Label(
          string: text.runs.map(\.string).joined(),
          origin: CGPoint(x: placed.origin.x + text.origin.x, y: placed.origin.y + text.origin.y),
          width: ZoneTextLayout.width(text.runs))
      }
    }
  }

  func testTheHeaderIsTheSameOpenAndCollapsedAndFoldsWhereItIsNotResolve() throws {
    let zone = zone([comment("own", pending: true), comment("sent", pending: false)])
    zone.language = .ja
    let open = zone.picture(width: 600)
    zone.isCollapsed = true
    let collapsed = zone.picture(width: 600)
    let fold = try XCTUnwrap(buttons(of: open)[.collapse], "開いた頭は、押すと畳む")
    XCTAssertEqual(buttons(of: collapsed)[.expand], fold, "畳んだ頭は、同じ所を押すと開く")
    XCTAssertNil(buttons(of: open)[.expand])
    XCTAssertNil(buttons(of: collapsed)[.collapse])
    let resolve = try XCTUnwrap(buttons(of: open)[.resolve])
    XCTAssertEqual(buttons(of: collapsed)[.resolve], resolve, "「解決」は同じ所に在る")
    XCTAssertFalse(fold.intersects(resolve), "畳む・開く場所は「解決」に重ならない")
    let head = texts(of: open).filter { $0.origin.y < fold.maxY }
    XCTAssertEqual(head.count, 3, "前提: 開いた頭の字は、「行 N」・状態・「解決」")
    for label in head {
      XCTAssertTrue(texts(of: collapsed).contains(label), "「\(label.string)」は、畳んでも同じ所に在る")
    }

    for isCollapsed in [false, true] {
      zone.isCollapsed = isCollapsed
      zone.isWriting = true
      let writing = buttons(of: zone.picture(width: 600))
      XCTAssertNil(writing[.resolve], "前提: 書き込みの最中は「解決」を押せない")
      XCTAssertEqual(
        writing[isCollapsed ? .expand : .collapse], fold, "押せない「解決」の所は、畳む・開く場所にならない")
      zone.isWriting = false
    }
  }

  func testACollapsedThreadShowsAnArrivingEditInTheOpenThread() {
    let own = comment("own", pending: true)
    let zone = zone([own])
    zone.language = .ja
    zone.isCollapsed = true
    XCTAssertEqual(Set(buttons(of: zone.picture(width: 600)).keys), [.expand, .resolve])

    zone.setEdits(["own": PullRequestState.EditDraft(body: "直しかけ", comment: own)])
    let editing = Set(buttons(of: zone.picture(width: 600)).keys)
    XCTAssertTrue(
      editing.isSuperset(of: [.save(comment: "own"), .cancelEdit(comment: "own")]),
      "開いた姿で編集の欄が出る")
    XCTAssertFalse(editing.contains(.expand))
    XCTAssertFalse(editing.contains(.collapse), "編集の欄が在る間は、頭を押しても畳めない")

    zone.setEdits([:])
    XCTAssertEqual(
      Set(buttons(of: zone.picture(width: 600)).keys), [.expand, .resolve], "編集の欄が無くなれば、畳んだ姿に戻る")
  }

  func testATruncatedStringKeepsTheLongestPrefixThatFits() {
    let fonts = [Theme.Typography.editorPrThreadHead, Theme.Typography.editorPrThreadAuthor]
    let strings = [
      "同じ種別のイベントだけを畳む条件は、tail を置き換える前のここで確かめておきたいです。",
      "a-rather-long-login-name", "WAVE AVATAR fi ffl To Ty", "絵文字 👍🏽🇯🇵 と e\u{301}\u{301} の後",
    ]
    for font in fonts {
      let width = { (string: String) in PrCommentStyle.width(string, font) }
      for string in strings {
        let characters = Array(string)
        for limit in stride(from: 1, through: width(string).rounded(.up) + 2, by: 1) {
          let cut = PrCommentPicture.truncated(string, font: font, width: limit)
          let context = "「\(string)」幅 \(limit) → 「\(cut)」"
          XCTAssertLessThanOrEqual(width(cut), limit, "幅を超えない: \(context)")
          let fitted = PrCommentPicture.fitted(string, font: font, width: limit)
          if width(string) <= limit { XCTAssertEqual(cut, string, "収まる文は省かない: \(context)") }
          guard cut != string else {
            XCTAssertEqual(fitted, string, context)
            continue
          }
          guard !cut.isEmpty else {
            XCTAssertGreaterThan(width("…"), limit, "「…」が入る幅で空にしない: \(context)")
            XCTAssertNil(fitted, context)
            continue
          }
          XCTAssertTrue(cut.hasSuffix("…"), context)
          let kept = cut.dropLast().count
          XCTAssertEqual(String(characters.prefix(kept)) + "…", cut, "字の塊の境で切る: \(context)")
          XCTAssertGreaterThan(
            width(String(characters.prefix(kept + 1)) + "…"), limit,
            "もう 1 字入る所で切らない: \(context)")
          XCTAssertEqual(fitted, kept == 0 ? nil : cut, "1 字でも残せれば出す: \(context)")
        }
      }
    }
  }

  func testTruncatedHandlesHugeSingleLinesAndRTLQuicklyAndAccurately() {
    let font = Theme.Typography.editorPrTodoText
    let limit: CGFloat = 200
    let hugeASCII = String(repeating: "a", count: 65_536)
    let combiningAttack = "e" + String(repeating: "\u{0301}", count: 5_000)
    let rtlHuge = "\u{202E}" + String(repeating: "مرحبا بالعالم ", count: 2_000)
    let start = Date()
    let asciiCut = PrCommentPicture.truncated(hugeASCII, font: font, width: limit)
    let combiningCut = PrCommentPicture.truncated(combiningAttack, font: font, width: limit)
    let rtlCut = PrCommentPicture.truncated(rtlHuge, font: font, width: limit)
    XCTAssertLessThan(Date().timeIntervalSince(start), 2.0, "長大 1 行・RTL でもメインスレッドを止めない")

    for (name, input, cut) in [
      ("ASCII 65536", hugeASCII, asciiCut),
      ("結合記号連打", combiningAttack, combiningCut),
      ("RTL 長大行", rtlHuge, rtlCut),
    ] {
      XCTAssertTrue(cut.hasSuffix("…"), "\(name): 末尾に「…」が付く")
      XCTAssertLessThanOrEqual(
        PrCommentStyle.width(cut, font), limit, "\(name): 幅 \(limit) を超えない")
      let prefix = cut.dropLast()
      XCTAssertTrue(input.hasPrefix(prefix), "\(name): 元の書記素境界を壊さない")
    }
    let asciiPrefix = asciiCut.dropLast()
    XCTAssertFalse(asciiPrefix.isEmpty, "ASCII 65536: プレフィックスが空退化しない")
    XCTAssertGreaterThan(
      PrCommentStyle.width(String(hugeASCII.prefix(asciiPrefix.count + 1)) + "…", font), limit,
      "ASCII 65536: +1 文字では幅上限を超える")
    XCTAssertFalse(rtlCut.dropLast().isEmpty, "RTL 長大行: プレフィックスが空退化しない")
    XCTAssertEqual(combiningCut, "…", "結合記号連打: 1 書記素が上限を超えるため「…」のみになる")
  }

  func testACollapsedSummaryNeverDropsAtAWidthBetweenWiderAndNarrowerOnesThatShowIt() throws {
    let own = GitHubPullRequestReview.Comment(
      id: "own", author: "nakatake-long-login",
      body: "tail を置き換える前に、畳む条件を確かめたいです。",
      createdAt: Date(timeIntervalSince1970: 100), isPending: true, canEdit: true, canDelete: true)
    let thread = zone([own])
    thread.language = .ja
    thread.isCollapsed = true
    let summary = try XCTUnwrap(own.author) + " " + PrCommentPicture.firstLine(own.body)
    let shown = { (picture: ZonePicture) -> Label? in
      self.texts(of: picture).first {
        $0.string == summary
          || ($0.string.hasSuffix("…") && summary.hasPrefix($0.string.dropLast()))
      }
    }
    let kept = { (label: Label?) -> Int in
      guard let label else { return 0 }
      return label.string == summary ? summary.count : label.string.count - 1
    }
    let start = Theme.Layout.editorPrThreadMaxWidth + Theme.Layout.editorPrThreadRight + 1
    var wider = kept(shown(thread.picture(width: start)))
    XCTAssertEqual(wider, summary.count, "前提: 幅 \(start) では要約の全部が出る")
    for width in stride(from: start - 1, through: 240, by: -1) {
      let picture = thread.picture(width: width)
      let label = shown(picture)
      let now = kept(label)
      XCTAssertLessThanOrEqual(now, wider, "幅 \(width): 要約が、1 つ広い幅より長く出ている")
      if now == 0 {
        XCTAssertLessThanOrEqual(wider, 1, "幅 \(width): 要約が、まだ字を残せる幅で消えた")
      }
      if let label {
        for other in texts(of: picture) where other != label {
          XCTAssertTrue(
            label.origin.x + label.width <= other.origin.x
              || other.origin.x + other.width <= label.origin.x,
            "幅 \(width): 要約が「\(other.string)」に重なる")
        }
      }
      wider = now
    }
    XCTAssertLessThan(wider, summary.count, "前提: いちばん狭い幅では、要約の末尾を省いている")
  }
}

extension PrCommentPictureTests {
  func testARememberedRelativeTimeMatchesTheElapsedText() {
    let day: TimeInterval = 24 * 60 * 60
    for language in [Language.ja, .en] {
      for elapsed: TimeInterval in [10, 59, 61, 3540, 3599, 3601, day - 1, day + 1, 3 * day + 5] {
        let date = Date(timeIntervalSinceNow: -elapsed)
        for _ in 0..<2 {
          XCTAssertEqual(
            PrCommentStyle.ago(date, language),
            ElapsedText.ago(date, now: Date(), language: language), "\(language)・\(elapsed) 秒前")
        }
      }
    }
  }

  private func labels(of picture: ZonePicture) -> [String] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .text(let text) = element else { return nil }
      return text.runs.map(\.string).joined()
    }
  }

  func testARedrawAtTheSameWidthTypesetsNothing() {
    let own = comment("own", pending: true)
    let thread = zone([own, comment("sent", pending: false), comment("other", pending: false)])
    thread.band = .failure(String(repeating: "書き込めませんでした。", count: 20))
    thread.notice = .detached
    let collapsed = zone([comment("first", pending: false), comment("second", pending: false)])
    collapsed.isCollapsed = true
    let editing = zone([own, comment("sent", pending: false)])
    editing.setEdits(["own": PullRequestState.EditDraft(body: own.body, comment: own)])
    let draft = PrCommentZone(subject: .draft(1), lines: .at(.new, 4), fieldID: "draft:1")
    let zones = [
      "開いたスレッド": thread, "畳んだスレッド": collapsed, "編集の欄のあるスレッド": editing,
      "新しいコメントの欄": draft,
    ]
    for (name, zone) in zones {
      zone.language = .ja
      let field = zone.editors["own"]?.composer ?? zone.composer
      field.setText("下書き", on: nil)
      for width: CGFloat in [240, 320, 900] {
        _ = zone.picture(width: width)
        pumpMain(until: { !zone.isTypesetting }, "本文を組み終える")
        let first = zone.picture(width: width)
        if zone === thread, width == 240 {
          XCTAssertTrue(
            labels(of: first).contains { $0.hasSuffix("…") }, "前提: 狭い幅では、末尾を省いた字がある")
        }
        let typeset = PrCommentStyle.typesetCount
        zone.zone(.entered(PrCommentControl.delete(comment: "own")))
        _ = zone.picture(width: width)
        field.setText("1 行目\n2 行目", on: nil)
        _ = zone.picture(width: width)
        XCTAssertEqual(
          PrCommentStyle.typesetCount - typeset, 0, "\(name)・幅 \(width): 描き直しで字を組んだ回数")
        zone.zone(.exited(PrCommentControl.delete(comment: "own")))
        field.setText("下書き", on: nil)
      }
    }
  }
}
