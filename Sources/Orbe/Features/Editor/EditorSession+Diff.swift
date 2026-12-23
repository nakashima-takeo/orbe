import Foundation
import OrbeEditorCore

/// 差分の並び——画面とモードごとのスロット（`DiffSlot`）に保持している一覧（識別つき）と個別の 2 つを持ち、
/// 画面ごとの表示モード（`DiffMode`）で本体に出すスロットを決める。
extension EditorSession {
  /// スロットごとの差分状態（保持している一覧・個別・一覧の見出しパスから入った個別の固定の戻り先）。
  struct DiffSlotState {
    var heldList: (id: DiffListID, list: EditorDiffList)?
    var single: EditorDiffList?
    var pinnedReturnList: DiffListID?
  }

  /// Changes 変更タブの個別の差分の戻り先の決め方。
  enum DiffReturn: Equatable {
    /// 一覧の見出しパスから入った個別——常に入った一覧へ戻る（その一覧を保持する）。
    case fixed(DiffListID)
    /// 一覧以外（左の列・⌘P・`open_diff`）から開いた個別——押した時点の戻り先へ戻り、一致するときだけ保持している一覧を
    /// 再利用する。
    case dynamic(keeping: DiffListID?)

    var pinnedList: DiffListID? {
      if case .fixed(let id) = self { return id }
      return nil
    }

    var keptList: DiffListID? {
      switch self {
      case .fixed(let id): id
      case .dynamic(let keeping): keeping
      }
    }
  }

  /// 画面 `screen` の今の表示モード（既定は `.primary`）。
  func diffMode(on screen: EditorScreen) -> DiffMode {
    activeModes[screen] ?? .primary
  }

  /// 画面 `screen` で現在アクティブな差分スロット（Files は nil）。
  func activeSlot(on screen: EditorScreen) -> DiffSlot? {
    switch (screen, diffMode(on: screen)) {
    case (.changes, .primary): .changes
    case (.changes, .commits): .changesCommit
    case (.pullRequest, .primary): .pullRequest
    case (.pullRequest, .commits): .pullRequestCommit
    case (.files, _): nil
    }
  }

  /// 画面 `screen` の表示モードを `mode` に替える（変化時のみ通知する）。
  func selectDiffMode(_ mode: DiffMode, on screen: EditorScreen) {
    guard screen != .files, diffMode(on: screen) != mode else { return }
    activeModes[screen] = mode
    onChange?()
  }

  /// diff `id` を、対象スロットの個別の差分として開く。`activatesMode` が真なら、そのスロットの表示モードも同時に有効化する。
  /// 同じ対象の個別の差分が開いていればそれを返し、違えば前の個別を手放して入れ替える。保持している一覧は、`returnTo` の残す
  /// 識別と同じなら残し、違えば手放す（nil は残さない）。固定の戻り先は `.changes` スロットで `.fixed` のときだけ覚え、
  /// `.dynamic` では外す。テキスト面か面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗し、前の状態は変わらない。
  @discardableResult
  func openDiff(
    _ id: EditorDiff.Key, returnTo target: DiffReturn = .dynamic(keeping: nil),
    activatesMode: Bool = true
  ) throws -> EditorDiff {
    let slot = id.kind.slot
    let pinned = slot == .changes ? target.pinnedList : nil
    let kept = target.keptList
    let modeChanged = activatesMode && diffMode(on: slot.screen) != slot.mode
    if let current = diff(in: slot), current.id == id {
      let pinChanged = slot == .changes && pinnedReturnList(in: slot) != pinned
      if slot == .changes { slots[slot, default: DiffSlotState()].pinnedReturnList = pinned }
      let released = releaseHeldList(in: slot, unless: kept)
      if activatesMode { activeModes[slot.screen] = slot.mode }
      if released || pinChanged || modeChanged { onChange?() }
      return current
    }
    let made = try makeDiffList(.single, lead: nil, files: [id], slot: slot)
    setSingle(made, in: slot, pinnedReturnList: pinned)
    releaseHeldList(in: slot, unless: kept)
    if activatesMode { activeModes[slot.screen] = slot.mode }
    onChange?()
    guard let diff = made.single else { preconditionFailure("個別の差分の並びは区画の差分を持つ") }
    return diff
  }

  /// 一覧 `id` を対象スロットの本体に出し、そのスロットの表示モードを有効化して個別を手放す。
  /// 同じ識別の一覧を保持していれば、ファイルの列を `files` に替えてそれを出す（位置と区画ごとの状態は残る）。違えば前の一覧を
  /// 手放し、先頭の絵の区画 `lead` を添えて作る。面の並びを作れなければ `EditorSurfaceError.noMetalDevice` で失敗し、前の状態は変わらない。
  @discardableResult
  func showDiffList(
    _ id: DiffListID, files: [EditorDiff.Key], lead: (any EditorDiffLead)?
  ) throws -> EditorDiffList {
    let slot = id.slot
    let list: EditorDiffList
    if let held = heldDiffList(in: slot), held.id == id {
      list = held.list
      list.setFiles(files)
    } else {
      list = try makeDiffList(.files, lead: lead, files: files, slot: slot)
      let previous = heldDiffList(in: slot)?.list
      setHeldList((id, list), in: slot)
      previous?.close()
    }
    setSingle(nil, in: slot)
    activeModes[slot.screen] = slot.mode
    onChange?()
    return list
  }

  // MARK: - スロット参照

  /// スロット `slot` の、保持している一覧の識別と並び。
  func heldDiffList(in slot: DiffSlot) -> (id: DiffListID, list: EditorDiffList)? {
    slots[slot]?.heldList
  }

  /// 画面 `screen` のアクティブなスロットの、保持している一覧の識別と並び。
  func heldDiffList(on screen: EditorScreen) -> (id: DiffListID, list: EditorDiffList)? {
    activeSlot(on: screen).flatMap(heldDiffList(in:))
  }

  /// スロット `slot` の、一覧の見出しパスから入った個別の固定の戻り先。
  func pinnedReturnList(in slot: DiffSlot) -> DiffListID? {
    slots[slot]?.pinnedReturnList
  }

  /// 画面 `screen` のアクティブなスロットの固定の戻り先。
  func pinnedReturnList(on screen: EditorScreen) -> DiffListID? {
    activeSlot(on: screen).flatMap(pinnedReturnList(in:))
  }

  /// スロット `slot` の本体に出る差分の並び——個別があれば個別、無ければ保持している一覧。
  func diffList(in slot: DiffSlot) -> EditorDiffList? {
    slots[slot]?.single ?? slots[slot]?.heldList?.list
  }

  /// 画面 `screen` のアクティブなスロットの本体に出る差分の並び（Files は nil）。
  func diffList(on screen: EditorScreen) -> EditorDiffList? {
    activeSlot(on: screen).flatMap(diffList(in:))
  }

  /// スロット `slot` の個別の差分（個別でなければ nil）。
  func diff(in slot: DiffSlot) -> EditorDiff? { diffList(in: slot)?.single }

  /// 画面 `screen` のアクティブなスロットの個別の差分（個別でなければ nil）。
  func diff(on screen: EditorScreen) -> EditorDiff? { diffList(on: screen)?.single }

  /// スロット `slot` で現在開いているコミットの OID（個別または保持一覧がコミットでなければ nil）。
  func commitOid(in slot: DiffSlot) -> String? {
    if case .commit(let commit)? = diff(in: slot)?.id.kind { return commit.oid }
    if case .commit(let oid, _)? = heldDiffList(in: slot)?.id { return oid }
    return nil
  }

  /// PR の 2 スロット（変更ファイル側・コミット側）の個別または保持一覧が指す PR の状態（無ければ nil）。
  var pullRequestState: PullRequestState? {
    if case .pullRequest(let state)? = diff(in: .pullRequest)?.id.kind { return state }
    if case .pullRequestOverview(let state)? = heldDiffList(in: .pullRequest)?.id { return state }
    if case .commit(let commit)? = diff(in: .pullRequestCommit)?.id.kind {
      return commit.origin.pullRequestState
    }
    if case .commit(_, let origin)? = heldDiffList(in: .pullRequestCommit)?.id {
      return origin.pullRequestState
    }
    return nil
  }

  /// Changes 変更タブの差分の並び（一覧と個別。一覧から先に）。
  var changesDiffLists: [EditorDiffList] {
    guard let state = slots[.changes] else { return [] }
    return [state.heldList?.list, state.single].compactMap { $0 }
  }

  /// Changes の差分の並び（一覧と個別）が用意している区画の新しい側の文書（重ねない）。
  var diffDocuments: [EditorDocument] {
    var seen = Set<ObjectIdentifier>()
    return changesDiffLists.flatMap(\.documents).filter {
      seen.insert(ObjectIdentifier($0)).inserted
    }
  }

  /// 文書 `document` を使っている Changes の差分のうち `isStale` のものを、同じ対象で作り直す（ディスクの姿から読み直す）。
  /// 一覧を先に作り直す（一覧は区画を手放すだけで、すぐには作らない）ので、個別が作り直すときに、手放す文書を一覧から拾わない。
  /// 個別を作り直せなければ、個別を閉じる。
  func remakeDiffs(
    using document: EditorDocument, where isStale: (EditorDiff) -> Bool = { _ in true }
  ) {
    for list in changesDiffLists {
      guard let diff = list.diff(using: document), isStale(diff), !list.remake(diff.id) else {
        continue
      }
      setSingle(nil, in: .changes)
    }
  }

  // MARK: - 閉じと解放

  /// 指定スロット `slot` の差分の並び（保持している一覧と個別）だけを閉じる。
  func closeDiff(in slot: DiffSlot) {
    guard diffList(in: slot) != nil else { return }
    setSingle(nil, in: slot)
    releaseHeldList(in: slot, unless: nil)
    onChange?()
  }

  /// 画面 `screen` の全スロットの差分の並びを閉じる。
  func closeDiff(on screen: EditorScreen) {
    if closeSlots(on: screen) { onChange?() }
  }

  /// 画面 `screen` の全スロットの差分の並びを閉じ、表示モードを `.primary` へ戻す。
  /// 実変化があったときのみ 1 回通知して `true` を返し、変化が無ければ通知せず `false` を返す。
  @discardableResult
  func resetDiffs(on screen: EditorScreen) -> Bool {
    var changed = closeSlots(on: screen)
    if screen != .files, diffMode(on: screen) != .primary {
      activeModes[screen] = .primary
      changed = true
    }
    if changed { onChange?() }
    return changed
  }

  private func closeSlots(on screen: EditorScreen) -> Bool {
    var closed = false
    for slot in DiffSlot.allCases where slot.screen == screen && diffList(in: slot) != nil {
      setSingle(nil, in: slot)
      releaseHeldList(in: slot, unless: nil)
      closed = true
    }
    return closed
  }

  /// スロット `slot` の個別を `list` に替え、前の個別を手放す（区画が使っていた文書は、持ち主が無くなれば閉じる）。
  func setSingle(
    _ list: EditorDiffList?, in slot: DiffSlot, pinnedReturnList: DiffListID? = nil
  ) {
    let previous = slots[slot]?.single
    slots[slot, default: DiffSlotState()].single = list
    if slot == .changes {
      slots[slot, default: DiffSlotState()].pinnedReturnList =
        list == nil ? nil : pinnedReturnList
    }
    previous?.close()
  }

  /// スロット `slot` の保持している一覧を `entry` に差し替える。
  func setHeldList(_ entry: (id: DiffListID, list: EditorDiffList)?, in slot: DiffSlot) {
    slots[slot, default: DiffSlotState()].heldList = entry
  }

  /// スロット `slot` の保持している一覧を、識別が `kept` でなければ手放す。手放したら true。
  @discardableResult
  func releaseHeldList(in slot: DiffSlot, unless kept: DiffListID?) -> Bool {
    guard let held = heldDiffList(in: slot), held.id != kept else { return false }
    setHeldList(nil, in: slot)
    held.list.close()
    return true
  }

  /// 全スロットの差分の並びを手放し、全画面の表示モードを `.primary` へ戻す（通知しない）。
  func releaseDiffs() {
    for slot in DiffSlot.allCases {
      setSingle(nil, in: slot)
      releaseHeldList(in: slot, unless: nil)
    }
    activeModes = [:]
  }

  func makeDiffList(
    _ shape: EditorDiffList.Shape, lead: (any EditorDiffLead)?, files: [EditorDiff.Key],
    slot: DiffSlot
  ) throws -> EditorDiffList {
    let list = try EditorDiffList(
      shape: shape, lead: lead, files: files, usesActionGutter: slot == .changes,
      surfaces: surfaces,
      documentStack: { [unowned self] in documentStack(of: $0) },
      makeDiff: { [unowned self] id in
        try EditorDiff(id: id, documents: diffSideDocuments, surfaces: surfaces)
      })
    list.onRelease = { [weak self] diff in self?.release(diff.document) }
    return list
  }

  /// diff が新しい側の文書を引く口と、替わったと知らせる口（このセッション）。
  var diffSideDocuments: EditorDiff.Documents {
    EditorDiff.Documents(
      open: { [unowned self] url in try document(for: url) },
      switched: { [weak self] previous in self?.diffDocumentSwitched(from: previous) })
  }

  /// 区画の差分の新しい側の文書が替わった——前の文書は、列に無ければ閉じる。
  func diffDocumentSwitched(from previous: EditorDocument?) {
    release(previous)
    onChange?()
  }
}
