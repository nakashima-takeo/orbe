import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 差分のファイルの見出しの絵（`DiffHeaderPicture`）と進捗リング（`DiffHeaderGlyphs`）——
/// PR 見出しの戻りボタン「概要」・右側部品列（未解決数・確認済み・開く）の右端寄せ・狭幅時のフォルダ先頭省略と非退行、
/// Changes 見出しの 3 状態（全ステージ済み紫面＋ホバー切替・一部ステージ済み進捗リングと 0 件/境界保護・未ステージの
/// `canStage`/`canDiscard` 反映・`canOpenFile == false` 非クリック）を検証する。
///
/// 壊れると何が起きるか。PR の見出しへステージ操作や区切り線が混入する・未解決数が押せる誤認や色違いになる・狭幅で
/// 部品が重なる。Changes の見出しで進捗リングが 0 件や全件で誤表示・クラッシュする・操作不能ファイルにボタンが出る。
@MainActor
final class DiffHeaderPictureTests: OrbeTestCase {
  fileprivate func key(_ path: String) -> EditorDiff.Key {
    EditorDiff.Key(root: "/r", path: path, kind: .workingTree)
  }

  fileprivate func file(_ path: String, _ badge: GitStatus.Badge, opens: Bool) -> ScmChanges.File {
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
    XCTAssertNil(buttons[.stageFile], "PR 見出しにステージボタンが混入しない")
    XCTAssertNil(buttons[.unstageFile], "PR 見出しに解除ボタンが混入しない")
    XCTAssertNil(buttons[.discardFile], "PR 見出しに破棄ボタンが混入しない")
    XCTAssertEqual(trailingDividers(in: single, minX: width / 2), 0, "PR 見出しの右側に区切り線を引かない")
    XCTAssertFalse(hasTopRule(single), "rulesTop が false なら上端罫線を引かない")
    verifyPullRequestListAndUnlistedHeaders(width: width)
  }

  private func verifyPullRequestListAndUnlistedHeaders(width: CGFloat) {
    let clean = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: DiffFileHeader(
          key("Sources/a.swift"), facts: .pullRequest(.deleted, isViewed: false), mark: .none),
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
    XCTAssertNil(cleanButtons[.openFile], "PR の削除ファイルは「開く」を押せない")
    XCTAssertTrue(hasTopRule(clean), "rulesTop が true なら上端に罫線を引く")

    let unlisted = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: DiffFileHeader(
          key("Sources/a.swift"), facts: .pullRequest(nil, isViewed: false), mark: .none),
        lineCounts: nil, navigation: .path, unresolvedCount: 0, isPullRequest: true,
        collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    XCTAssertNil(headerButtons(in: unlisted)[.viewed], "変更ファイルに無い PR ファイルは確認済みボタンを出さない")
  }

  /// Changes の見出しは戻りボタン「一覧」、右端寄せのアイコンボタン列（未ステージ・`canStage`/`canDiscard` 制御・
  /// 一部ステージ済み＋進捗リング・0 件/片側 0 件/境界外進捗でのリング省略）を構成する。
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
    let trailingTexts = unstaged.layers.flatMap(\.layer.elements).compactMap { element -> String? in
      guard case .text(let line) = element, line.origin.x >= width / 2 else { return nil }
      return line.runs.map(\.string).joined()
    }
    XCTAssertTrue(trailingTexts.isEmpty, "Changes の右側操作列はアイコンのみでテキストを出さない")
    XCTAssertFalse(
      texts.contains(L10n.format(.editorPrHeaderUnresolved, .ja, 3)), "Changes に未解決数は出さない")
    let open = try XCTUnwrap(unstagedButtons[.openFile])
    let stage = try XCTUnwrap(unstagedButtons[.stageFile])
    let discard = try XCTUnwrap(unstagedButtons[.discardFile])
    XCTAssertEqual(open.maxX, width - Theme.Layout.editorDiffHeaderTrailing, accuracy: 0.5)
    XCTAssertLessThan(discard.maxX, stage.minX)
    XCTAssertLessThan(stage.maxX, open.minX)

    // サブモジュール相当: canStage/canDiscard の各組合せでボタンと区切り線が出し分けられる
    let stageOnly = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .unstaged(canStage: true, canDiscard: false), isPullRequest: false,
        collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    XCTAssertNil(headerButtons(in: stageOnly)[.discardFile], "canDiscard == false は破棄ボタン省略")
    XCTAssertNotNil(headerButtons(in: stageOnly)[.stageFile])
    XCTAssertEqual(trailingDividers(in: stageOnly, minX: width / 2), 1)

    let neither = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .unstaged(canStage: false, canDiscard: false), isPullRequest: false,
        collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    XCTAssertNil(headerButtons(in: neither)[.discardFile])
    XCTAssertNil(headerButtons(in: neither)[.stageFile])
    XCTAssertEqual(trailingDividers(in: neither, minX: width / 2), 0, "ステージ系部品が空なら区切り線も省略")

    try verifyPartialHeaderRingAndBoundaryOmission(header: header, width: width)
  }

  private func verifyPartialHeaderRingAndBoundaryOmission(
    header: DiffFileHeader, width: CGFloat
  ) throws {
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
    XCTAssertTrue(containsImage(ringImage, in: partial), "有効進捗比ありなら進捗リングを置く")

    // progress == nil および境界外（0/0・全件完了）ではリング画像を置かない
    let ringless: [DiffStageProgress?] = [
      nil, .init(staged: 0, total: 0), .init(staged: 2, total: 2),
    ]
    for progress in ringless {
      let pic = DiffHeaderPicture.compose(
        DiffHeaderValue(
          header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
          stageState: .partial(progress, canStage: false), isPullRequest: false,
          collapsed: false, rulesTop: false, language: .ja),
        hovered: nil, width: width)
      XCTAssertNotNil(headerButtons(in: pic)[.unstageFile])
      XCTAssertNil(headerButtons(in: pic)[.stageFile], "canStage == false はステージボタン省略")
      XCTAssertEqual(
        imageCount(in: pic, minX: width / 2), 2,
        "進捗リング省略時は右側画像が unstage と openFile の 2 枚のみ（空白枠や不正リングを置かない）")
    }
  }

  /// 全ステージ済みは紫見出し面＋紫上下罫線＋ホバー時 `✓→−` 切替、
  /// `stageState == nil` は区切り線なしで開くアイコンのみ、`canOpenFile == false` は開く非クリックになる。
  func testChangesHeaderShowsStagedSurfaceHoverAndOmitsActionsWhenNoStageState() throws {
    let header = DiffFileHeader(
      key("Sources/a.swift"),
      facts: .changes(file("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let width: CGFloat = 900

    let stagedValue = DiffHeaderValue(
      header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
      stageState: .staged, isPullRequest: false, collapsed: false, rulesTop: true, language: .ja)
    let staged = DiffHeaderPicture.compose(stagedValue, hovered: nil, width: width)
    let stagedHovered = DiffHeaderPicture.compose(stagedValue, hovered: .unstageFile, width: width)
    let stagedBoxes = staged.layers.flatMap(\.layer.elements).compactMap { element -> ZoneBox? in
      if case .box(let box) = element { box } else { nil }
    }
    XCTAssertTrue(
      stagedBoxes.contains { $0.fill == Theme.Color.editorDiffHeaderStagedGround },
      "全ステージ済みは紫見出し面")
    XCTAssertEqual(
      stagedBoxes.filter {
        $0.frame.height == Theme.Stroke.hairline
          && $0.fill == Theme.Color.editorDiffHeaderStagedLine
      }.count, 2, "rulesTop == true の全ステージ済みは上下とも紫罫線")
    XCTAssertNotNil(headerButtons(in: staged)[.unstageFile])
    XCTAssertNil(headerButtons(in: staged)[.stageFile])
    XCTAssertNil(headerButtons(in: staged)[.discardFile])
    XCTAssertTrue(containsImage(DiffHeaderGlyphs.headerStagedCheck, in: staged), "通常時は ✓ アイコン")
    XCTAssertTrue(
      containsImage(DiffHeaderGlyphs.headerStagedMinusLit, in: stagedHovered), "ホバー時は − アイコンへ切替")

    let noOpenHeader = DiffFileHeader(
      key("Sources/gone.swift"),
      facts: .changes(file("Sources/gone.swift", .deleted, opens: false), usesDocument: false),
      mark: .none)
    let noStage = DiffHeaderPicture.compose(
      DiffHeaderValue(
        header: noOpenHeader, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: nil, isPullRequest: false, collapsed: false, rulesTop: false, language: .ja),
      hovered: nil, width: width)
    let noStageButtons = headerButtons(in: noStage)
    XCTAssertNil(noStageButtons[.openFile], "canOpenFile == false は開くボタンにヒット領域を置かない")
    XCTAssertNil(noStageButtons[.stageFile])
    XCTAssertNil(noStageButtons[.unstageFile])
    XCTAssertNil(noStageButtons[.discardFile])
    XCTAssertEqual(trailingDividers(in: noStage, minX: width / 2), 0, "ステージ系部品が無ければ右側区切り線を省略する")
  }

  /// 進捗リングの 60 段階量子化・0 件／片側 0 件境界保護・同一バケット `NSImage` キャッシュ参照同一性を検証する。
  func testProgressRingQuantizationAndCaching() throws {
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 0, total: 0)))
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 0, total: 3)))
    XCTAssertNil(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 3, total: 3)))
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 1, total: 1000)), 1)
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 999, total: 1000)), 59)
    XCTAssertEqual(DiffHeaderGlyphs.progressRingBucket(for: .init(staged: 1, total: 2)), 30)

    let imgA = try XCTUnwrap(DiffHeaderGlyphs.progressRing(for: .init(staged: 1, total: 2)))
    let imgB = try XCTUnwrap(DiffHeaderGlyphs.progressRing(for: .init(staged: 2, total: 4)))
    XCTAssertTrue(imgA === imgB, "同じ量子化バケットは同一 NSImage 参照を返す")
    XCTAssertNil(DiffHeaderGlyphs.progressRing(for: .init(staged: 0, total: 2)))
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

  private func trailingDividers(in picture: ZonePicture, minX: CGFloat) -> Int {
    picture.layers.flatMap(\.layer.elements).filter { element in
      guard case .box(let box) = element else { return false }
      return box.frame.minX >= minX && box.frame.width == Theme.Stroke.hairline
        && box.frame.height == Theme.Layout.editorDiffHeaderDivider
    }.count
  }

  private func containsImage(_ target: NSImage, in picture: ZonePicture) -> Bool {
    picture.layers.flatMap(\.layer.elements).contains {
      if case .image(let img) = $0 { return img.image === target }
      return false
    }
  }

  private func imageCount(in picture: ZonePicture, minX: CGFloat) -> Int {
    picture.layers.flatMap(\.layer.elements).filter { element in
      if case .image(let img) = element { return img.frame.minX >= minX }
      return false
    }.count
  }
}

extension DiffHeaderPictureTests {
  /// `.partial` 見出しの `−`（`.unstageFile`）押下直後に `.unstaged` の `↶`（`.discardFile`）へ差し替わったとき、
  /// 同期 `.exited(.unstageFile)` → `.entered(.discardFile)` で即解除されずホバー強調と押下を抑止し、
  /// ポインタ離脱後に通常通り復帰する。
  func testUnstagePressGuardsSameSlotDiscardUntilPointerExits() {
    let header = DiffFileHeader(
      key("Sources/a.swift"),
      facts: .changes(file("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    func makeValue(_ stageState: DiffHeaderStageState?) -> DiffHeaderValue {
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: stageState, isPullRequest: false, collapsed: false, rulesTop: false,
        language: .ja)
    }

    var pressed: [DiffHeaderControl] = []
    let zone = DiffHeaderZone(derive: {
      makeValue(.partial(DiffStageProgress(staged: 1, total: 2), canStage: true))
    })
    zone.onPress = { pressed.append($0) }
    _ = zone.picture(width: 900)

    zone.zone(.entered(AnyHashable(DiffHeaderControl.unstageFile)))
    XCTAssertEqual(zone.hovered, .unstageFile)
    zone.zone(.pressed(AnyHashable(DiffHeaderControl.unstageFile)))
    XCTAssertEqual(pressed, [.unstageFile])
    zone.update(makeValue(.unstaged(canStage: true, canDiscard: true)))
    XCTAssertNil(zone.hovered, "差し替え直後はホバー強調を落とす")

    zone.zone(.exited(AnyHashable(DiffHeaderControl.unstageFile)))
    zone.zone(.entered(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertNil(zone.hovered, "ポインタ離脱前は `.discardFile` のホバー強調を抑止")
    zone.zone(.pressed(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(pressed, [.unstageFile], "ポインタ離脱前の連打 `.discardFile` を抑止")

    zone.zone(.exited(AnyHashable(DiffHeaderControl.discardFile)))
    zone.zone(.entered(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(zone.hovered, .discardFile, "離脱後の再進入でホバー強調が復帰")
    zone.zone(.pressed(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(pressed, [.unstageFile, .discardFile], "離脱後は破棄操作が通る")

    zone.update(makeValue(.partial(DiffStageProgress(staged: 1, total: 2), canStage: true)))
    zone.zone(.entered(AnyHashable(DiffHeaderControl.unstageFile)))
    zone.zone(.pressed(AnyHashable(DiffHeaderControl.unstageFile)))
    zone.zone(.exited(AnyHashable(DiffHeaderControl.unstageFile)))
    zone.update(makeValue(.unstaged(canStage: true, canDiscard: true)))
    zone.zone(.entered(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(zone.hovered, .discardFile, "差し替わり前に離脱済みなら通常通りホバーできる")
  }
}
