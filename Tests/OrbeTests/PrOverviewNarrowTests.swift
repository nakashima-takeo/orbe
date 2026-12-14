import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR の概要の絵は、本体（エディターの右の、一覧を出す領域）がどれほど狭くても区分の幅で組み、1 行に収まらない行は、
/// 区分の右端（ページの右の余白の手前）で切れる。同じ行に並ぶ部品どうしは重ならない。ブランチの名前は中ほどを省き、
/// それでも入らなければ、手元とのずれを次の行へ送って折り返す。状態の表は狭ければ詳細が先に縮む。
///
/// 壊れると何が起きるか。頭の行・ブランチの行・説明・状態の表・未解決のスレッドのどれかの部品が区分の右端を越える・
/// 見出しの注記やスレッドの本文が右端のボタンに重なる。ずれの文が次の行へ送られず、ブランチの札が読めない幅まで潰れる。
@MainActor
final class PrOverviewNarrowTests: OrbeTestCase {
  private let value = PrOverviewValue(
    head: PrOverviewValue.Head(
      number: 131, title: "エージェントのフックの登録と通知の経路を整理し、届いた順に配る", author: "mio",
      commitCount: 3, additions: 312, deletions: 148, isDraft: false,
      headRef: "feature/agent-hooks-registry-and-emit-buffer", baseRef: "release/2026-12-main",
      drift: .diverged(ahead: 2, behind: 1), descriptionOpen: true),
    status: PrOverviewValue.Status(
      results: try? PrFixtureResults(head: { "head" }).read().get(), failed: false, checksOpen: true
    ),
    threads: PrOverviewValue.Threads(
      unresolved: [
        PullRequestState.UnresolvedThread(
          thread: "t1", comment: "c1", path: "src/agent/StateHooks.swift",
          lines: GitHubLineRange(start: nil, end: GitHubLine(side: .new, line: 45)),
          author: "sora", firstLine: "オーバーレイを閉じたとき、端末へ first responder が戻ることをテストで固定したいです。",
          createdAt: Date(timeIntervalSince1970: 0), isPlaceable: true),
        PullRequestState.UnresolvedThread(
          thread: "t2", comment: "c2", path: "README.md", lines: nil, author: nil,
          firstLine: "行選択で未変更の行が含まれた場合の扱い", createdAt: Date(timeIntervalSince1970: 0),
          isPlaceable: false),
      ], resolved: 4, now: Date(timeIntervalSince1970: 600)),
    language: .ja)

  /// どの幅でも、説明を含む全区分の部品が区分の右端を越えず、スレッド行の本文と「表示」・見出しと注記も重ならない。
  func testEveryPartStaysInsideTheSectionWidthWithoutOverlap() throws {
    XCTAssertNotNil(value.status.results, "前提: 結果がある")
    let bodySource = "概要の長い説明文。リンク [詳細](https://example.com) と `inline_code` を含む段落。"
    for width in [1100, 480, 320, 120] as [CGFloat] {
      let content = PrOverviewPicture.contentWidth(width)
      let body = PrCommentBody.make(
        bodySource, comment: PrOverviewPicture.descriptionID, suggestion: nil, width: content)
      let head = PrOverviewPicture.head(value.head, hovered: nil, width: content, language: .ja)
      let status = PrOverviewPicture.status(
        value.status, hovered: nil, width: content, language: .ja)
      let threads = try PrOverviewPicture.threads(
        XCTUnwrap(value.threads), hovered: nil, width: content, language: .ja)
      let picture = PrOverviewPicture.compose(
        head: head, description: .init(layer: body.layer, height: body.height), status: status,
        threads: threads)
      let rightLimit = Theme.Layout.editorPrOverviewLeading + content + 0.5
      for (origin, layer) in picture.layers {
        for element in layer.elements {
          XCTAssertLessThanOrEqual(
            origin.x + Self.right(of: element), rightLimit, "本体の幅 \(width): 区分の右端を越える部品がある")
        }
        for text in layer.texts {
          for (line, lineOrigin) in zip(text.typeset.lines, text.origins) {
            XCTAssertLessThanOrEqual(
              origin.x + lineOrigin.x + line.width, rightLimit,
              "本体の幅 \(width): 選べる文の行が区分の右端を越える")
          }
        }
      }
      assertThreadRowsDoNotOverlapShowButton(threads, width: width)
      assertSectionTitleAndNoteDoNotOverlap(threads, width: width)
    }
  }

  /// ブランチの行は、広ければ省略なし 1 行、中間幅では名前を中ほどで省いて 1 行を維持し、さらに狭ければ下限を下回らずに
  /// ずれを次の行へ送り、極狭幅ではずれの文を折り返して全文を保つ。
  func testNarrowBranchLineTruncatesNamesThenMovesAndWrapsDrift() {
    let head = PrOverviewValue.Head(
      number: 131, title: "題", author: nil, commitCount: 3, additions: 1, deletions: 1,
      isDraft: false, headRef: "feature/agent-hooks-registry-and-buffer",
      baseRef: "release/2026-main", drift: .inSync, descriptionOpen: false)
    let wide = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(1100), language: .ja)
    let mid = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(620), language: .ja)
    let narrow = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(440), language: .ja)
    let wideTexts = Self.texts(in: wide)
    let midTexts = Self.texts(in: mid)
    let narrowTexts = Self.texts(in: narrow)

    XCTAssertTrue(wideTexts.contains(head.headRef), "広ければ名前は省かない")
    XCTAssertEqual(mid.height, wide.height, accuracy: 0.5, "中間幅では中略だけで 1 行を保つ")
    XCTAssertTrue(
      midTexts.contains { $0.hasPrefix("feat") && $0.contains("…") }, "中間幅では名前の中ほどを省く")
    XCTAssertGreaterThan(narrow.height, wide.height, "狭ければずれの文を次の行へ送る")
    let floor = ReadableName.floor(head.headRef, prefix: Theme.Layout.editorBarChipReadablePrefix)
    XCTAssertTrue(
      narrowTexts.contains { $0.hasPrefix(String(floor.dropLast())) && $0.contains("…") },
      "名前は読める下限（先頭 4 字＋…）を下回らない")

    let diverged = PrOverviewValue.Head(
      number: 131, title: "題", author: nil, commitCount: 3, additions: 1, deletions: 1,
      isDraft: false, headRef: head.headRef, baseRef: head.baseRef,
      drift: .diverged(ahead: 2, behind: 1), descriptionOpen: false)
    let twoLine = PrOverviewPicture.head(
      diverged, hovered: nil, width: PrOverviewPicture.contentWidth(480), language: .ja)
    let wrapped = PrOverviewPicture.head(
      diverged, hovered: nil, width: PrOverviewPicture.contentWidth(200), language: .ja)
    XCTAssertGreaterThan(wrapped.height, twoLine.height, "極狭幅ではずれの文が折り返される")
    let drift = PrPanelText.drift(.diverged(ahead: 2, behind: 1), LocalizationStore(language: .ja))
    let joined = Self.texts(in: wrapped).joined()
    XCTAssertTrue(joined.contains(drift), "折り返したずれの文は欠けずに全文が残る")

    // 幅 300pt 付近（見本が入らない狭幅）では先頭 2〜3 字の中略へ潰れず、下限（先頭 4 字＋「…」）になる。
    let baseFloor = ReadableName.floor(
      head.baseRef, prefix: Theme.Layout.editorBarChipReadablePrefix)
    let tight = PrOverviewPicture.head(
      head, hovered: nil, width: PrOverviewPicture.contentWidth(300), language: .ja)
    let tightTexts = Self.texts(in: tight)
    XCTAssertTrue(tightTexts.contains(floor), "見本が入らない狭幅では head が下限を返す: \(tightTexts)")
    XCTAssertTrue(tightTexts.contains(baseFloor), "見本が入らない狭幅では base が下限を返す: \(tightTexts)")
    XCTAssertFalse(
      tightTexts.contains { $0.contains("…") && $0 != floor && $0 != baseFloor },
      "先頭 2〜3 字の中略へ潰れない: \(tightTexts)")
  }

  /// 全角・絵文字を含む不均等なブランチ名でも、1 行表示と判定した幅で合計幅が空きを超過せず、ずれの文と「説明を表示」ボタンが残る。
  func testUnevenWideBranchNamesKeepDriftAndToggleButtonOnOneLine() throws {
    let head = PrOverviewValue.Head(
      number: 131, title: "題", author: nil, commitCount: 3, additions: 1, deletions: 1,
      isDraft: false, headRef: "機能/日本語ブランチ名がとても長いテスト🚀🎉",
      baseRef: "release/2026-main", drift: .inSync, descriptionOpen: false)
    let drift = PrPanelText.drift(.inSync, LocalizationStore(language: .ja))
    var checkedOneLine = false
    for bodyWidth in stride(from: 420 as CGFloat, through: 760, by: 4) {
      let contentWidth = PrOverviewPicture.contentWidth(bodyWidth)
      let section = PrOverviewPicture.head(head, hovered: nil, width: contentWidth, language: .ja)
      let texts = Self.texts(in: section)
      let buttons = section.layer.elements.compactMap { element -> PrOverviewControl? in
        guard case .button(let button) = element else { return nil }
        return button.id.base as? PrOverviewControl
      }
      // 1 行に収まった幅（高さが 2 行に増えていない幅）で、ずれの文と説明開閉ボタンが欠けない。
      let wideHeight = PrOverviewPicture.head(
        head, hovered: nil, width: PrOverviewPicture.contentWidth(1100), language: .ja
      ).height
      if abs(section.height - wideHeight) < 0.5 {
        checkedOneLine = true
        XCTAssertTrue(
          texts.contains(drift), "幅 \(bodyWidth): 1 行表示のずれの文が省略・消失しない")
        XCTAssertTrue(
          buttons.contains(.description), "幅 \(bodyWidth): 1 行表示で「説明を表示」ボタンが消えない")
      }
      for element in section.layer.elements {
        XCTAssertLessThanOrEqual(
          Self.right(of: element), contentWidth + 0.5, "幅 \(bodyWidth): 右端を越える部品がある")
      }
    }
    XCTAssertTrue(checkedOneLine, "前提: 1 行表示の境界幅を通過した")
  }

  /// 状態の表が狭いときは詳細が先に縮み、チェック行の「ログを表示」「折りたたむ」・チェック一覧の「ログを表示」が右端に残って重ならない。
  /// 行とチェック一覧それぞれの右端ボタン境界幅でもボタンが欠けず重ならない。
  func testStatusTableShrinksDetailBeforeButtonsAtNarrowWidths() throws {
    let viewLog = L10n.string(.editorPrViewLog, .ja)
    let collapseChecks = L10n.string(.editorPrCollapseChecks, .ja)
    let valueLeft =
      Theme.Layout.editorPrStatusPadLeading + Theme.Layout.editorPrStatusLabel
      + Theme.Layout.editorPrStatusGap
    let valueEnd = valueLeft + Theme.Layout.editorPrStatusValue
    let rowGap = Theme.Layout.editorPrStatusGap
    let rowButtonsWidth =
      (rowGap + Strip.buttonWidth(viewLog, trailing: false))
      + (rowGap + Strip.buttonWidth(collapseChecks, trailing: false))
    let rowBoundaryWidth =
      valueEnd + rowButtonsWidth + Theme.Layout.editorPrStatusPadTrailing + rowGap / 2

    for contentWidth in [PrOverviewPicture.contentWidth(540), rowBoundaryWidth] {
      let section = PrOverviewPicture.status(
        value.status, hovered: nil, width: contentWidth, language: .ja)
      let buttons = statusButtons(in: section)
      let logButton = try XCTUnwrap(
        buttons.first {
          if case .log = $0.0 { true } else { false }
        }?.1, "幅 \(contentWidth): 失敗チェックの「ログを表示」ボタンが残る")
      let checksButton = try XCTUnwrap(
        buttons.first { $0.0 == .checks }?.1, "幅 \(contentWidth): チェック一覧開閉ボタンは残る")
      XCTAssertLessThan(
        logButton.maxX, checksButton.minX, "幅 \(contentWidth): 「ログを表示」は「折りたたむ」の左に重ならず並ぶ")
      let checkLogButtons = buttons.filter {
        if case .checkLog = $0.0 { true } else { false }
      }
      XCTAssertFalse(checkLogButtons.isEmpty, "幅 \(contentWidth): 前提: チェック一覧の「ログを表示」ボタンがある")
      assertStatusButtonsDoNotOverlapText(
        section, buttons: buttons, width: contentWidth,
        labels: (collapse: collapseChecks, viewLog: viewLog))
    }

    // チェック一覧の行の右端ボタン境界幅（valueLeft + buttonWidth 付近）でも「ログを表示」が残存し他テキストと重ならない。
    let checkGap = Theme.Layout.editorPrStatusDetailGap
    let viewLogWidth = Strip.buttonWidth(viewLog, trailing: false)
    let checkListBoundaryWidth =
      valueLeft + viewLogWidth + Theme.Layout.editorPrStatusPadTrailing + checkGap / 2
    let checkBoundarySection = PrOverviewPicture.status(
      value.status, hovered: nil, width: checkListBoundaryWidth, language: .ja)
    let checkBoundaryButtons = statusButtons(in: checkBoundarySection)
    let boundaryCheckLogs = checkBoundaryButtons.filter {
      if case .checkLog = $0.0 { true } else { false }
    }
    let expectedCheckLogs =
      value.status.results?.checks.filter {
        $0.url.flatMap { UntrustedLink($0, localHosts: []).webURL } != nil
      }.count ?? 0
    XCTAssertEqual(
      boundaryCheckLogs.count, expectedCheckLogs,
      "チェック一覧の境界幅 \(checkListBoundaryWidth) でも全行の「ログを表示」ボタンが残る")
    assertStatusButtonsDoNotOverlapText(
      checkBoundarySection, buttons: checkBoundaryButtons, width: checkListBoundaryWidth,
      labels: (collapse: collapseChecks, viewLog: viewLog))
  }

  private func statusButtons(in section: PrOverviewPicture.Section) -> [(PrOverviewControl, CGRect)]
  {
    section.layer.elements.compactMap { element -> (PrOverviewControl, CGRect)? in
      guard case .button(let button) = element,
        let control = button.id.base as? PrOverviewControl
      else { return nil }
      return (control, button.frame)
    }
  }

  private func assertStatusButtonsDoNotOverlapText(
    _ section: PrOverviewPicture.Section, buttons: [(PrOverviewControl, CGRect)], width: CGFloat,
    labels: (collapse: String, viewLog: String)
  ) {
    let buttonLabels: [PrOverviewControl: String] = Dictionary(
      uniqueKeysWithValues: buttons.map { control, _ in
        switch control {
        case .checks: (control, labels.collapse)
        case .log, .checkLog: (control, labels.viewLog)
        default: (control, "")
        }
      })
    for (control, frame) in buttons {
      XCTAssertLessThanOrEqual(
        frame.maxX, width + 0.5, "幅 \(width): ボタン \(control) が区分の右端を越える")
      let ownLabel = buttonLabels[control]
      for element in section.layer.elements {
        guard case .text(let line) = element else { continue }
        let string = line.runs.map(\.string).joined()
        let rect = CGRect(
          x: line.origin.x, y: line.origin.y - 6, width: ZoneTextLayout.width(line.runs), height: 1)
        if string == ownLabel, frame.contains(CGPoint(x: line.origin.x, y: frame.midY)) { continue }
        XCTAssertFalse(
          rect.intersects(frame), "幅 \(width): 狭幅の状態表で「\(string)」がボタン \(control) に重なる")
      }
    }
  }

  /// スレッド行の本文・場所の字が右端の「表示」ボタンに重ならない。
  private func assertThreadRowsDoNotOverlapShowButton(
    _ section: PrOverviewPicture.Section, width: CGFloat
  ) {
    let showLabel = L10n.string(.editorPrShowThread, .ja)
    let showButtons = section.layer.elements.compactMap { element -> CGRect? in
      guard case .button(let button) = element, case .show? = button.id.base as? PrOverviewControl
      else { return nil }
      return button.frame
    }
    for button in showButtons {
      for element in section.layer.elements {
        guard case .text(let line) = element else { continue }
        let string = line.runs.map(\.string).joined()
        guard string != showLabel else { continue }
        let hitsRow = button.minY - 12 <= line.origin.y && line.origin.y <= button.maxY + 12
        guard hitsRow else { continue }
        let maxX = line.origin.x + ZoneTextLayout.width(line.runs)
        XCTAssertLessThanOrEqual(
          maxX, button.minX + 0.5, "本体の幅 \(width): 「\(string)」が表示ボタンに重なる")
      }
    }
  }

  /// 区分の見出し（左）と右端の注記（「解決済み N」）が重ならない。
  private func assertSectionTitleAndNoteDoNotOverlap(
    _ section: PrOverviewPicture.Section, width: CGFloat
  ) {
    struct Span {
      let text: String
      let minX: CGFloat
      let maxX: CGFloat
    }
    let resolvedNote = L10n.format(.editorPrResolvedThreads, .ja, 4)
    let headingLines = section.layer.elements.compactMap { element -> Span? in
      guard case .text(let line) = element, line.origin.y < Theme.Layout.editorPrSectionTop + 26
      else { return nil }
      let string = line.runs.map(\.string).joined()
      return Span(
        text: string, minX: line.origin.x, maxX: line.origin.x + ZoneTextLayout.width(line.runs))
    }
    guard let note = headingLines.first(where: { $0.text == resolvedNote }) else { return }
    for item in headingLines where item.text != resolvedNote {
      XCTAssertLessThanOrEqual(
        item.maxX, note.minX + 0.5, "本体の幅 \(width): 見出し「\(item.text)」が右端注記に重なる")
    }
  }

  private static func texts(in section: PrOverviewPicture.Section) -> [String] {
    section.layer.elements.compactMap { element in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
  }

  /// 要素の右端（字は組んだ幅で）。
  private static func right(of element: ZoneElement) -> CGFloat {
    switch element {
    case .box(let box): box.frame.maxX
    case .image(let image): image.frame.maxX
    case .button(let button): button.frame.maxX
    case .field(let field): field.frame.maxX
    case .text(let line): line.origin.x + ZoneTextLayout.width(line.runs)
    }
  }
}
