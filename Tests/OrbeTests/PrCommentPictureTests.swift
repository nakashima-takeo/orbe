import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// スレッドの絵の、狭い幅での並び。壊れると、コメントの行の左の並び（書いた人・時刻・「未送信」）が「編集」「削除」に重なって
/// 読めなくなり、重なった所を押すと「削除」が当たって、未送信のコメントが確認なしに消える。1 行の札の字が、札の外へ
/// はみ出す。
@MainActor
final class PrCommentPictureTests: OrbeTestCase {
  private func comment(_ id: String, pending: Bool) -> GitHubPullRequestReview.Comment {
    .init(
      id: id, author: "a-rather-long-login-name", body: "本文の先頭の 1 行。本文の先頭の 1 行。",
      createdAt: Date(timeIntervalSince1970: 100), isPending: pending, canEdit: true,
      canDelete: true)
  }

  private func zone(_ comments: [GitHubPullRequestReview.Comment]) -> PrCommentZone {
    let lines = GitHubLineRange(
      start: GitHubLine(side: .new, line: 146), end: GitHubLine(side: .new, line: 147))
    return PrCommentZone(
      subject: .thread(
        GitHubPullRequestReview.Thread(
          id: "T", path: "a.txt", lines: lines, isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false, comments: comments)), lines: lines,
      fieldID: "thread:T")
  }

  /// 絵 `picture` の「編集」「削除」の矩形に、ほかの字が掛からず、ほかの押せる場所も重ならない。
  private func assertEditAndDeleteAreClear(
    _ picture: ZonePicture, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    var buttons: [(control: PrCommentControl, frame: CGRect)] = []
    /// 字の行の文と、矩形（字の幅と基線の点だけを持つ、高さ 0）。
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

  /// 狭い幅でも、開いたスレッドのコメントの行の「編集」「削除」に、左の並びの字と、ほかの押せる場所が重ならない。
  func testEditAndDeleteStayClearOfTheLeftSideAtNarrowWidths() {
    for width: CGFloat in [200, 254, 280, 320, 400, 900] {
      let thread = zone([comment("own", pending: true), comment("sent", pending: false)])
      thread.language = .ja
      assertEditAndDeleteAreClear(thread.picture(width: width), "コメントの行・幅 \(width)")
    }
  }

  /// 絵 `picture` の押せる場所。
  private func controls(of picture: ZonePicture) -> [PrCommentControl] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? PrCommentControl
    }
  }

  /// 絵 `picture` の字の行の右端のうち、いちばん右のもの。
  private func textRight(of picture: ZonePicture) -> CGFloat {
    picture.layers.flatMap { placed in
      placed.layer.elements.compactMap { element -> CGFloat? in
        guard case .text(let text) = element else { return nil }
        return placed.origin.x + text.origin.x + ZoneTextLayout.width(text.runs)
      }
    }.max() ?? 0
  }

  /// 畳んだ 1 行の札の押せる場所は、札の全体（開く）だけ。畳んで札になっているスレッドに編集の欄が届いたら（同じ PR の
  /// diff をほかの所で開いて「編集」を押した）、開いた姿で編集の欄を出し、「折りたたむ」は押せない。編集の欄が無くなれば、
  /// 札に戻る。
  func testACollapsedBannerOnlyOpensAndShowsAnArrivingEditInTheOpenThread() {
    let own = comment("own", pending: true)
    let zone = zone([own])
    zone.language = .ja
    zone.isCollapsed = true
    XCTAssertEqual(controls(of: zone.picture(width: 600)), [.expand], "札の押せる場所は、開くだけ")

    zone.setEdits(["own": PullRequestState.EditDraft(body: "直しかけ", comment: own)])
    let editing = Set(controls(of: zone.picture(width: 600)))
    XCTAssertTrue(
      editing.isSuperset(of: [.save(comment: "own"), .cancelEdit(comment: "own")]),
      "開いた姿で編集の欄が出る")
    XCTAssertFalse(editing.contains(.expand))
    XCTAssertFalse(editing.contains(.collapse), "編集の欄が在る間は「折りたたむ」を押せない")

    zone.setEdits([:])
    XCTAssertEqual(controls(of: zone.picture(width: 600)), [.expand], "編集の欄が無くなれば、札に戻る")
  }

  /// 幅に収まる文は、省かずにそのまま返す。末尾を省いた文は、どの幅でも、「…」を付けて幅に収まる先頭のうち、いちばん
  /// 長いものを残す。「…」しか入らない幅では「…」だけ、それも入らない幅では空になる。`fitted` が nil を返すのは、1 字も
  /// 残せない幅だけ。
  func testATruncatedStringKeepsTheLongestPrefixThatFits() {
    let fonts = [Theme.Typography.editorPrBanner, Theme.Typography.editorPrBannerAuthor]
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

  /// 札の幅を、本文の全部が出る幅から 1 ずつ狭めていくと、本文の先頭 1 行と書いた人のそれぞれについて、残る字の数は、減る
  /// だけで増えない（途中の幅でだけ消えて、それより狭い幅でまた出ることがない）。消えるのは、残る字が 1 字まで減った後
  /// だけ（まだ字を残せる幅では消えない）。どの幅でも、字は札の右端を越えない。始める幅は、字の幅から決める
  /// （字の幅はテストを回す Mac で違うので、決まった幅で本文の全部が出るとは限らない）。
  func testABannerNeverDropsItsTextAtAWidthBetweenWiderAndNarrowerOnesThatShowIt() throws {
    let own = GitHubPullRequestReview.Comment(
      id: "own", author: "nakatake-long-login",
      body: "同じ種別のイベントだけを畳む条件は、tail を置き換える前のここで確かめておきたいです。",
      createdAt: Date(timeIntervalSince1970: 100), isPending: true, canEdit: true, canDelete: true)
    let banner = zone([own])
    banner.language = .ja
    banner.isCollapsed = true
    /// 絵の字のうち、`whole` の先頭に当たるもの（末尾を省いたものを含む）の、残した字の数（出ていなければ 0）。
    let kept = { (picture: ZonePicture, whole: String) -> Int in
      picture.layers.flatMap { $0.layer.elements }.compactMap { element -> Int? in
        guard case .text(let text) = element else { return nil }
        let string = text.runs.map(\.string).joined()
        if string == whole { return whole.count }
        guard string.hasSuffix("…"), whole.hasPrefix(string.dropLast()) else { return nil }
        return string.count - 1
      }.max() ?? 0
    }
    let body = PrCommentPicture.firstLine(own.body)
    let author = try XCTUnwrap(own.author)
    // 本文の全部の幅に、本文のほかの並び（書いた人・「未送信」の札・行の札）が収まる幅を足した幅から始める。
    let start = (900 + PrCommentStyle.width(body, Theme.Typography.editorPrBanner)).rounded(.up)
    let widest = banner.picture(width: start)
    var wider = (body: kept(widest, body), author: kept(widest, author))
    XCTAssertEqual(wider.body, body.count, "前提: 幅 \(start) では本文の全部が出る")
    XCTAssertEqual(wider.author, author.count, "前提: 幅 \(start) では書いた人の全部が出る")
    for width in stride(from: start - 1, through: 240, by: -1) {
      let picture = banner.picture(width: width)
      let now = (body: kept(picture, body), author: kept(picture, author))
      XCTAssertLessThanOrEqual(now.body, wider.body, "幅 \(width): 本文が、1 つ広い幅より長く出ている")
      XCTAssertLessThanOrEqual(now.author, wider.author, "幅 \(width): 書いた人が、1 つ広い幅より長く出ている")
      if now.body == 0 {
        XCTAssertLessThanOrEqual(wider.body, 1, "幅 \(width): 本文が、まだ字を残せる幅で消えた")
      }
      if now.author == 0 {
        XCTAssertLessThanOrEqual(wider.author, 1, "幅 \(width): 書いた人が、まだ字を残せる幅で消えた")
      }
      XCTAssertLessThanOrEqual(
        textRight(of: picture), max(240, width - Theme.Layout.editorPrBannerRight),
        "幅 \(width): 字が札の右端を越える")
      wider = now
    }
    XCTAssertEqual(wider.body, 0, "前提: いちばん狭い幅では、本文は出ない（消える所を通っている）")
  }

  /// コメントの相対時刻の文は、覚えを通しても、経った長さから組み立てた文と同じ——分・時間・日の境の前後でも、言語を
  /// 替えても。壊れると、コメントの時刻が、別の長さや別の言語の文で出る。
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

  /// 絵 `picture` の字の行の文。
  private func labels(of picture: ZonePicture) -> [String] {
    picture.layers.flatMap { $0.layer.elements }.compactMap { element in
      guard case .text(let text) = element else { return nil }
      return text.runs.map(\.string).joined()
    }
  }

  /// スレッドと欄の絵は、同じ幅で描き直しても（ホバー・欄の行の数の変化）、字を組まない——字の幅と、末尾を省いた結果は、
  /// 最初に組んだときに覚える。末尾を省く狭い幅でも、どの姿（開いたスレッド・畳んだ頭の帯・1 行の札・編集の
  /// 欄のあるスレッド・新しいコメントの欄）でも同じ。壊れると、ホバーと打鍵のたびの main の仕事が、絵の字の数だけ増える（開いたスレッドでは
  /// コメントの数に比例する）。
  func testARedrawAtTheSameWidthTypesetsNothing() {
    let own = comment("own", pending: true)
    let thread = zone([own, comment("sent", pending: false), comment("other", pending: false)])
    thread.failure = String(repeating: "書き込めませんでした。", count: 20)
    let collapsed = zone([comment("first", pending: false), comment("second", pending: false)])
    collapsed.isCollapsed = true
    let banner = zone([own])
    banner.isCollapsed = true
    let editing = zone([own, comment("sent", pending: false)])
    editing.setEdits(["own": PullRequestState.EditDraft(body: own.body, comment: own)])
    let draft = PrCommentZone(subject: .draft(1), lines: .at(.new, 4), fieldID: "draft:1")
    let zones = [
      "開いたスレッド": thread, "畳んだ頭の帯": collapsed, "1 行の札": banner,
      "編集の欄のあるスレッド": editing, "新しいコメントの欄": draft,
    ]
    for (name, zone) in zones {
      zone.language = .ja
      let field = zone.editors["own"]?.composer ?? zone.composer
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
        field.setText("", on: nil)
      }
    }
  }
}
