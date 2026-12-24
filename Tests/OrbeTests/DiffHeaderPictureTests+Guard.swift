import AppKit
import OrbeEditorCore
import XCTest

@testable import Orbe

/// 見出しの誤破棄防止（`DiffHeaderZone` 単体）と抑止中カーソル（`.arrow`）の検証。
extension DiffHeaderPictureTests {
  /// 誤破棄防止抑止中（`discardBlocked: true`）は `.discardFile` のホバー強調を抑止し、ポインタ形も `.arrow` にする。
  func testDiscardBlockedUsesArrowCursorAndSuppressesHoverHighlight() throws {
    let header = DiffFileHeader(
      headerKey("Sources/a.swift"),
      facts: .changes(headerFile("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let value = DiffHeaderValue(
      header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
      stageState: .unstaged(canStage: true, canDiscard: true), style: .changes,
      collapsed: false, rulesTop: false, language: .ja)

    let normal = DiffHeaderPicture.compose(value, hovered: .discardFile, width: 900)
    let blocked = DiffHeaderPicture.compose(
      value, hovered: .discardFile, width: 900, discardBlocked: true)

    let normalButton = try XCTUnwrap(zoneButton(for: .discardFile, in: normal))
    let blockedButton = try XCTUnwrap(zoneButton(for: .discardFile, in: blocked))
    XCTAssertEqual(normalButton.cursor, .pointingHand)
    XCTAssertEqual(blockedButton.cursor, .arrow, "抑止中は .arrow カーソルにする")
    XCTAssertTrue(containsImage(DiffHeaderGlyphs.headerDiscardLit, in: normal))
    XCTAssertTrue(
      containsImage(DiffHeaderGlyphs.headerDiscard, in: blocked), "抑止中は通常アイコンのまま強調しない")
  }

  /// `.partial` 見出しの `−`（`.unstageFile`）押下直後に同一スロットの `.unstaged`（`.discardFile`）へ差し替わったとき、
  /// `redraw` 内の同期 `.entered(.discardFile)` で `.blocking` を確定し、非同期・別スロット（`.staged`）では残留しない。
  func testUnstagePressGuardsSameSlotDiscardUntilPointerExits() throws {
    let rig = makeGuardRig()

    // 1. 同一スロット遷移＋同期 .entered(.discardFile) → 抑止確定（ホバーなし・.arrow・押下抑止）
    rig.pressUnstageAndSwapToUnstaged()
    XCTAssertNil(rig.zone.hovered)
    XCTAssertEqual(rig.discardCursor(), NSCursor.arrow)
    rig.zone.zone(.pressed(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.pressed, [.unstageFile], "抑止中は .discardFile 押下を無視")

    // 離脱→再進入で通常復帰
    rig.currentControl = nil
    rig.zone.zone(.exited(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.discardCursor(), NSCursor.pointingHand)
    rig.currentControl = .discardFile
    rig.zone.zone(.entered(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.zone.hovered, .discardFile)
    rig.zone.zone(.pressed(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.pressed, [.unstageFile, .discardFile])

    // 2. redraw 時に枠外（同期 .entered(.discardFile) なし）なら即解除し残留しない
    rig.zone.update(rig.value(.partial(DiffStageProgress(staged: 1, total: 2), canStage: true)))
    rig.pointerOnSlot = false
    rig.pressUnstageAndSwapToUnstaged()
    XCTAssertEqual(rig.discardCursor(), NSCursor.pointingHand, "同期 .entered が来なければ即解除")
    rig.zone.zone(.entered(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.zone.hovered, .discardFile)

    // 3. `.staged`（スロット 0）→ `.unstaged(canStage: true, canDiscard: true)`（スロット 1）は別スロットのため非発動
    rig.pointerOnSlot = true
    rig.zone.update(rig.value(.staged))
    rig.pressUnstageAndSwapToUnstaged()
    XCTAssertEqual(rig.zone.hovered, .discardFile, ".staged からの別スロット遷移では誤発動しない")
    XCTAssertEqual(rig.discardCursor(), NSCursor.pointingHand)

    // 4. `.armed` 中（差し替え前）に `.exited(.unstageFile)` で離脱済みならガード解除され、差し替え後も通常通りホバー・押下できる
    rig.pointerOnSlot = true
    rig.zone.update(rig.value(.partial(DiffStageProgress(staged: 1, total: 2), canStage: true)))
    rig.currentControl = .unstageFile
    rig.zone.zone(.entered(AnyHashable(DiffHeaderControl.unstageFile)))
    rig.zone.zone(.pressed(AnyHashable(DiffHeaderControl.unstageFile)))
    rig.currentControl = nil
    rig.zone.zone(.exited(AnyHashable(DiffHeaderControl.unstageFile)))
    rig.zone.update(rig.value(.unstaged(canStage: true, canDiscard: true)))
    XCTAssertEqual(rig.discardCursor(), NSCursor.pointingHand, "差し替え前に離脱済みなら抑止しない")
    XCTAssertEqual(rig.zone.hovered, .discardFile, "差し替え前に離脱済みなら通常通りホバーできる")
    let pressedBefore = rig.pressed.count
    rig.zone.zone(.pressed(AnyHashable(DiffHeaderControl.discardFile)))
    XCTAssertEqual(rig.pressed.count, pressedBefore + 1, "差し替え前に離脱済みなら初回押下が通る")
    XCTAssertEqual(rig.pressed.last, .discardFile)
  }

  /// 見出しの持ち主の代わり——押下を覚え、描き直しのたびにポインタの乗る押せる場所を差し替え後の絵で引き直して知らせる。
  @MainActor
  private final class HeaderGuardRig: DiffHeaderZoneOwner {
    let key: EditorDiff.Key
    let header: DiffFileHeader
    let initial: DiffHeaderValue
    private(set) lazy var zone = DiffHeaderZone(key: key, owner: self)
    var pressed: [DiffHeaderControl] = []
    var pointerOnSlot = true
    var currentControl: DiffHeaderControl?

    init(key: EditorDiff.Key, header: DiffFileHeader) {
      self.key = key
      self.header = header
      initial = DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: .partial(DiffStageProgress(staged: 1, total: 2), canStage: true),
        style: .changes, collapsed: false, rulesTop: false, language: .ja)
    }

    func value(_ stageState: DiffHeaderStageState?) -> DiffHeaderValue {
      DiffHeaderValue(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: stageState, style: .changes, collapsed: false, rulesTop: false,
        language: .ja)
    }

    func pressUnstageAndSwapToUnstaged() {
      currentControl = .unstageFile
      zone.zone(.entered(AnyHashable(DiffHeaderControl.unstageFile)))
      zone.zone(.pressed(AnyHashable(DiffHeaderControl.unstageFile)))
      zone.update(value(.unstaged(canStage: true, canDiscard: true)))
    }

    func discardCursor() -> NSCursor? {
      Self.button(for: .discardFile, in: zone.picture(width: 900))?.cursor
    }

    static func button(for control: DiffHeaderControl, in picture: ZonePicture) -> ZoneButton? {
      picture.layers.flatMap(\.layer.elements).compactMap { element -> ZoneButton? in
        guard case .button(let button) = element, button.id == AnyHashable(control) else {
          return nil
        }
        return button
      }.first
    }

    func deriveValue(of zone: DiffHeaderZone) -> DiffHeaderValue? { initial }

    func menu(of zone: DiffHeaderZone) -> NSMenu? { nil }

    func redraw(_ zone: DiffHeaderZone) {
      let pic = zone.picture(width: 900)
      let next: DiffHeaderControl? =
        if pointerOnSlot {
          if Self.button(for: .discardFile, in: pic) != nil {
            .discardFile
          } else if Self.button(for: .unstageFile, in: pic) != nil {
            .unstageFile
          } else {
            nil
          }
        } else {
          nil
        }
      if next != currentControl {
        let prev = currentControl
        currentControl = next
        if let prev { zone.zone(.exited(AnyHashable(prev))) }
        if let next { zone.zone(.entered(AnyHashable(next))) }
      }
    }

    func header(_ zone: DiffHeaderZone, didPress control: DiffHeaderControl) {
      pressed.append(control)
    }

    func guardHost(of zone: DiffHeaderZone, for control: DiffHeaderControl)
      -> DiffHeaderZone.GuardHost?
    { nil }
  }

  private func makeGuardRig() -> HeaderGuardRig {
    let key = headerKey("Sources/a.swift")
    let header = DiffFileHeader(
      key,
      facts: .changes(headerFile("Sources/a.swift", .modified, opens: true), usesDocument: true),
      mark: .none)
    let rig = HeaderGuardRig(key: key, header: header)
    _ = rig.zone.picture(width: 900)
    return rig
  }

  private func zoneButton(for control: DiffHeaderControl, in picture: ZonePicture) -> ZoneButton? {
    HeaderGuardRig.button(for: control, in: picture)
  }
}
