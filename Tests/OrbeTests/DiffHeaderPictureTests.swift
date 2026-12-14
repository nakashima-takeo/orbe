import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 差分のファイルの見出しの絵（`DiffHeaderPicture`）——PR 見出しの戻りボタン「概要」・右側部品列（未解決数・確認済み・開く）の
/// 右端寄せと幅計算、狭幅時のフォルダ先頭省略、Changes 見出しの左詰め・区切り線への非退行。
///
/// 壊れると何が起きるか。PR の見出しで未解決スレッド数が押せる誤認や色違いになる・右側部品が左へ寄る・狭幅でファイル名や
/// 右側部品が重なる。Changes の見出しに PR の部品が混ざったり区切り線や左詰めが崩れたりする。
@MainActor
final class DiffHeaderPictureTests: OrbeTestCase {
  private func key(_ path: String) -> EditorDiff.Key {
    EditorDiff.Key(root: "/r", path: path, kind: .workingTree)
  }

  private func file(_ path: String, _ badge: GitStatus.Badge, opens: Bool) -> ScmChanges.File {
    ScmChanges.File(
      row: GitStatus.Row(path: path, originalPath: nil), badge: badge, opensAsFile: opens,
      discardMovesToTrash: false)
  }

  /// PR の見出しの絵は、個別なら左端に「概要」を置き（パスは押せない）、右側に未解決の数（押せず editorWaiting 色、0 なら出さない）・
  /// 確認済み（変更ファイル外なら出さない）・「開く」を右端へ寄せて並べる。一覧ではパスを押せ、`rulesTop` のときだけ上端罫線を引く。
  func testPullRequestHeaderDrawsBackOverviewAndRightAlignedTrailing() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift"), facts: .pullRequest(.modified, isViewed: false), mark: .none)
    let width: CGFloat = 900
    let single = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: GitLineCounts(added: 3, deleted: 1),
        navigation: .back(.overview), unresolvedCount: 2, isPullRequest: true, collapsed: nil,
        rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let elements = single.layers.flatMap(\.layer.elements)
    let textLines = elements.compactMap { element -> ZoneTextLine? in
      if case .text(let line) = element { line } else { nil }
    }
    let texts = textLines.map { $0.runs.map(\.string).joined() }
    let buttons = headerButtons(in: single)
    let unresolvedLabel = L10n.format(.editorPrHeaderUnresolved, .ja, 2)
    XCTAssertTrue(texts.contains(L10n.string(.editorPrOverview, .ja)), "PR 個別の戻りボタンは「概要」")
    XCTAssertTrue(texts.contains(unresolvedLabel), "未解決スレッド数を右側に表示する")
    XCTAssertTrue(texts.contains("v"), "PR 個別の確認済みボタンにはキーの札 v を付ける")
    XCTAssertTrue(texts.contains(L10n.string(.editorPrOpenFile, .ja)), "PR の開くボタンは「開く」")
    XCTAssertNil(buttons[.path], "個別ではパスは押せない")
    let unresolvedLine = try XCTUnwrap(
      textLines.first { $0.runs.map(\.string).joined() == unresolvedLabel })
    XCTAssertEqual(
      unresolvedLine.runs.first?.color, Theme.Color.editorWaiting, "未解決数は待ちの色で描く")
    let unresolvedRect = CGRect(
      x: unresolvedLine.origin.x, y: 0, width: ZoneTextLayout.width(unresolvedLine.runs), height: 36
    )
    XCTAssertFalse(
      buttons.values.contains { $0.intersects(unresolvedRect) }, "未解決数は押せる場所にならない")
    let open = try XCTUnwrap(buttons[.openFile])
    let viewed = try XCTUnwrap(buttons[.viewed])
    XCTAssertEqual(
      open.maxX, width - Theme.Layout.editorDiffHeaderTrailing, accuracy: 0.5, "右端へ寄せる")
    XCTAssertLessThan(viewed.maxX, open.minX, "確認済みの右に開くが並ぶ")
    XCTAssertFalse(hasTopRule(single), "rulesTop が false なら上端罫線を引かない")

    let clean = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: DiffFileHeader(
          key("Sources/a.swift"), facts: .pullRequest(nil, isViewed: false), mark: .none),
        lineCounts: nil, navigation: .path, unresolvedCount: 0, isPullRequest: true,
        collapsed: false, rulesTop: true, language: .ja),
      hovered: nil, width: width)
    let cleanTexts = clean.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    let cleanButtons = headerButtons(in: clean)
    XCTAssertFalse(
      cleanTexts.contains(L10n.format(.editorPrHeaderUnresolved, .ja, 0)), "未解決 0 件では出さない")
    XCTAssertNotNil(cleanButtons[.path], "一覧ではパスを押せる")
    XCTAssertNil(cleanButtons[.viewed], "変更ファイルに無い PR ファイルは確認済みボタンを出さない")
    XCTAssertTrue(hasTopRule(clean), "rulesTop が true なら上端に罫線を引く")
  }

  /// Changes の見出しは戻りボタン「一覧」、右端寄せのアイコンボタン列（未ステージ・一部ステージ済み＋進捗リング）を構成する。
  func testChangesHeaderShowsUnstagedAndPartialWithProgressRing() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift"),
      facts: .changes(file("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let width: CGFloat = 900

    let unstaged = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: GitLineCounts(added: 1, deleted: 0),
        navigation: .back(.list), unresolvedCount: 3,
        stageState: .unstaged(canStage: true, canDiscard: true), isPullRequest: false,
        collapsed: nil, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let texts = unstaged.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    let unstagedButtons = headerButtons(in: unstaged)
    XCTAssertTrue(texts.contains(L10n.string(.editorDiffBack, .ja)), "Changes の戻りは「一覧」")
    XCTAssertFalse(
      texts.contains(L10n.string(.editorScmOpenFile, .ja)), "Changes のファイルを開くはアイコンのみ")
    XCTAssertFalse(
      texts.contains(L10n.format(.editorPrHeaderUnresolved, .ja, 3)), "Changes に未解決数は出さない")
    let open = try XCTUnwrap(unstagedButtons[.openFile])
    let stage = try XCTUnwrap(unstagedButtons[.stageFile])
    let discard = try XCTUnwrap(unstagedButtons[.discardFile])
    XCTAssertEqual(open.maxX, width - Theme.Layout.editorDiffHeaderTrailing, accuracy: 0.5)
    XCTAssertEqual(open.width, Theme.Layout.editorDiffHeaderIconButtonWidth)
    XCTAssertLessThan(discard.maxX, stage.minX)
    XCTAssertLessThan(stage.maxX, open.minX)

    let partial = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .partial(.init(staged: 1, total: 2), canStage: true), isPullRequest: false,
        collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let partialButtons = headerButtons(in: partial)
    XCTAssertNotNil(partialButtons[.unstageFile])
    XCTAssertNotNil(partialButtons[.stageFile])
    XCTAssertNil(partialButtons[.discardFile])
    let ringImage = try XCTUnwrap(DiffHeaderGlyphs.progressRing(for: .init(staged: 1, total: 2)))
    let hasRing = partial.layers.flatMap(\.layer.elements).contains {
      if case .image(let img) = $0 { return img.image === ringImage }
      return false
    }
    XCTAssertTrue(hasRing, "有効進捗比ありなら進捗リングを置く")

    let partialNoRing = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .partial(nil, canStage: false), isPullRequest: false,
        collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    XCTAssertNotNil(headerButtons(in: partialNoRing)[.unstageFile])
    XCTAssertNil(headerButtons(in: partialNoRing)[.stageFile], "canStage == false はステージボタン省略")
  }

  /// 全ステージ済みは紫見出し面＋解除ボタン、競合・変更なしは区切り線なしで開くアイコンのみにする。
  func testChangesHeaderShowsStagedSurfaceAndOmitsActionsWhenConflicted() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift"),
      facts: .changes(file("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let width: CGFloat = 900

    let staged = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .staged, isPullRequest: false, collapsed: false, rulesTop: true, language: .ja),
      hovered: nil, width: width)
    let stagedGround = staged.layers.flatMap(\.layer.elements).compactMap { element -> NSColor? in
      if case .box(let box) = element, box.frame.minY == 0,
        box.frame.height == Theme.Layout.editorDiffHeader - Theme.Stroke.hairline
      {
        return box.fill
      }
      return nil
    }.first
    XCTAssertEqual(stagedGround, Theme.Color.editorDiffHeaderStagedGround, "全ステージ済みは紫見出し面")
    XCTAssertNotNil(headerButtons(in: staged)[.unstageFile])
    XCTAssertNil(headerButtons(in: staged)[.stageFile])

    let conflicted = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: nil, isPullRequest: false, collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let conflictedButtons = headerButtons(in: conflicted)
    XCTAssertNotNil(conflictedButtons[.openFile])
    XCTAssertNil(conflictedButtons[.stageFile])
    XCTAssertNil(conflictedButtons[.unstageFile])
    XCTAssertNil(conflictedButtons[.discardFile])
    let dividers = conflicted.layers.flatMap(\.layer.elements).filter { element in
      guard case .box(let box) = element else { return false }
      return box.frame.width == Theme.Stroke.hairline
        && box.frame.height == Theme.Layout.editorDiffHeaderDivider
    }
    XCTAssertEqual(dividers.count, 0, "ステージ系部品が無ければ右側区切り線を省略する")
  }

  /// 狭い幅の PR 見出しではフォルダが頭から省略されてファイル名は残り、右側部品列と重ならず幅内に収まる。
  func testNarrowPullRequestHeaderTruncatesFolderWithoutOverlappingTrailing() throws {
    let header = DiffFileHeader(
      key("Sources/Orbe/Features/Editor/PullRequest/VeryLongDirectoryName/StateHooks.swift"),
      facts: .pullRequest(.modified, isViewed: false), mark: .none)
    let width: CGFloat = 620
    let picture = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: GitLineCounts(added: 12, deleted: 4),
        navigation: .path, unresolvedCount: 2, isPullRequest: true, collapsed: false,
        rulesTop: true, language: .ja),
      hovered: nil, width: width)
    let texts = picture.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    let buttons = headerButtons(in: picture)
    XCTAssertTrue(texts.contains("StateHooks.swift"), "ファイル名は省略しない")
    XCTAssertTrue(texts.contains { $0.hasPrefix("…") }, "フォルダは頭から省略する")
    XCTAssertFalse(texts.contains("v"), "一覧の見出しの確認済みボタンにはキーの札 v を付けない")
    let path = try XCTUnwrap(buttons[.path])
    let viewed = try XCTUnwrap(buttons[.viewed])
    let open = try XCTUnwrap(buttons[.openFile])
    XCTAssertLessThan(path.maxX, viewed.minX, "パスが右側部品列に重ならない")
    XCTAssertLessThanOrEqual(open.maxX, width - Theme.Layout.editorDiffHeaderTrailing + 0.5)
  }

  private func headerButtons(in picture: ZonePicture) -> [DiffHeaderControl: CGRect] {
    Dictionary(
      uniqueKeysWithValues: picture.layers.flatMap(\.layer.elements).compactMap { element in
        guard case .button(let button) = element,
          let control = button.id.base as? DiffHeaderControl
        else { return nil }
        return (control, button.frame)
      })
  }

  private func hasTopRule(_ picture: ZonePicture) -> Bool {
    picture.layers.flatMap(\.layer.elements).contains { element in
      guard case .box(let box) = element else { return false }
      return box.frame.minY == 0 && box.frame.height == Theme.Stroke.hairline
    }
  }
}
