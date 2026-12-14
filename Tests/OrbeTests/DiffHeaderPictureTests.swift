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

  /// Changes の見出しは従来どおり、戻りボタン「一覧」、右側は左詰めで区切り線と「ファイルを開く」を並べる。
  func testChangesHeaderKeepsLeftAlignedDividerAndOpenFile() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift"),
      facts: .changes(file("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let width: CGFloat = 900
    let picture = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: GitLineCounts(added: 1, deleted: 0),
        navigation: .back(.list), unresolvedCount: 3, isPullRequest: false, collapsed: nil,
        rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let texts = picture.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
    let buttons = headerButtons(in: picture)
    XCTAssertTrue(texts.contains(L10n.string(.editorDiffBack, .ja)), "Changes の戻りは「一覧」")
    XCTAssertTrue(texts.contains(L10n.string(.editorScmOpenFile, .ja)), "Changes は「ファイルを開く」")
    XCTAssertFalse(
      texts.contains(L10n.format(.editorPrHeaderUnresolved, .ja, 3)), "Changes に未解決数は出さない")
    let open = try XCTUnwrap(buttons[.openFile])
    XCTAssertLessThan(open.maxX, width - 200, "Changes の右側部品は右端へ寄せず左から詰める")
    let dividers = picture.layers.flatMap(\.layer.elements).filter { element in
      guard case .box(let box) = element else { return false }
      return box.frame.width == Theme.Stroke.hairline
        && box.frame.height == Theme.Layout.editorDiffHeaderDivider
    }
    XCTAssertEqual(dividers.count, 2, "戻りボタンの後ろと「ファイルを開く」の前に区切り線がある")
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
