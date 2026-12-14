import AppKit
import OrbeEditorCore

/// 差分のファイルの見出しの値——絵に組むものの全部。左の列の一覧の持ち主が持つ事実と、文書の印と、並びの中の置き方から導く
/// （見出しのための状態は持たない）。
struct DiffHeaderValue: Equatable {
  let header: DiffFileHeader
  /// 追加と削除の行数（出さないなら nil）。
  let lineCounts: GitLineCounts?
  /// 一覧と個別を行き来する部品（出さないなら nil）。
  let navigation: DiffHeaderNavigation?
  /// PR のそのファイルの未解決のスレッドの数（PR 以外は 0）。
  let unresolvedCount: Int
  /// Changes 見出しのステージ状態（PR・競合・変更なしは nil）。
  var stageState: DiffHeaderStageState?
  let isPullRequest: Bool
  /// 一覧の折りたたみのトグル（畳んでいれば true。個別の差分はトグルを出さないので nil）。
  let collapsed: Bool?
  /// 上の罫線を引く（一覧の先頭でない区画、または概要の絵の直後の先頭区画）。
  let rulesTop: Bool
  let language: Language
}

/// 見出しの値のうち、pane がソース管理・PR のパネルの状態と、本体の表示の形（一覧か個別か）から導くもの。
struct DiffHeaderFacts: Equatable {
  let header: DiffFileHeader
  let lineCounts: GitLineCounts?
  let navigation: DiffHeaderNavigation?
  var unresolvedCount = 0
  var stageState: DiffHeaderStageState?
}

/// 一覧と個別を行き来する部品——個別の差分の左端の戻りボタン（「一覧」または「概要」）と、一覧の見出しのパス（そのファイルの
/// 個別を開く）。
enum DiffHeaderNavigation: Equatable {
  enum Back: Equatable {
    case list
    case overview
  }

  case back(Back)
  case path
}

/// 見出しの押せる場所（確認済みのチェックと「確認済みにする」は、同じ操作の別の場所）。
enum DiffHeaderControl: Hashable {
  case toggle
  case back
  case path
  case check
  case viewed
  case openFile
  case stageFile
  case unstageFile
  case discardFile
}

/// 差分のファイルの見出し——面の並びが区画の上端に描く絵（→ `DiffHeaderPicture`）。値は差分の並びが置き、押せる場所の
/// ホバーは見出しが持って描き直させ、押下は差分の並びへ知らせる。
@MainActor
final class DiffHeaderZone: SurfaceZone {
  /// `−`（`.unstageFile`）押下直後に同一座標へ出現する `↶`（`.discardFile`）の連続押下誤破棄を防ぐ守り。
  /// `.armed`: `.unstageFile` を押した直後（まだ `.discardFile` へ差し替わっていない）。
  /// `.blocking`: `.discardFile` へ差し替わった後（ポインタが枠から離脱するまでホバー強調と押下を抑止）。
  private enum DiscardGuard {
    case armed
    case blocking
  }

  /// 見出しの値（まだ導いていなければ nil。並びが絵を問うたときに `derive` で導く）。
  private(set) var value: DiffHeaderValue?
  private(set) var hovered: DiffHeaderControl?
  private var discardGuard: DiscardGuard?
  /// 並びが絵を問うた（並びが絵を持っている。値を導けず空の絵を返したときも）。
  private var asked = false
  /// 値を導く（差分の並びが置く）。
  var derive: () -> DiffHeaderValue?
  /// 絵を描き直させる処理と、押せる場所が押されたときの処理（どちらも差分の並びが置く）。
  var redraw: (DiffHeaderZone) -> Void = { _ in }
  var onPress: (DiffHeaderControl) -> Void = { _ in }

  init(derive: @escaping () -> DiffHeaderValue?) {
    self.derive = derive
  }

  /// 値を `next` にする。並びが絵を問うたことのある見出しで値が変われば描き直させる。
  func update(_ next: DiffHeaderValue?) {
    guard next != value else { return }
    updateDiscardGuard(for: next?.stageState)
    value = next
    if asked { redraw(self) }
  }

  /// 値を忘れる（近くの区画から外れた。次に絵を問われたときに導き直す）。
  func forget() {
    value = nil
    asked = false
    hovered = nil
    discardGuard = nil
  }

  func picture(width: CGFloat) -> ZonePicture {
    asked = true
    if value == nil { value = derive() }
    guard let value else { return ZonePicture(height: Theme.Layout.editorDiffHeader) }
    return DiffHeaderPicture.compose(value, hovered: hovered, width: width)
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      let control = id.base as? DiffHeaderControl
      switch discardGuard {
      case .blocking:
        if control == .discardFile {
          hover(nil)
          return
        }
        discardGuard = nil
      case .armed:
        if control != .unstageFile { discardGuard = nil }
      case nil:
        break
      }
      hover(control)
    case .exited(let id):
      let control = id.base as? DiffHeaderControl
      switch discardGuard {
      case .blocking:
        // 差し替え直後の同期 `.exited(.unstageFile)` では解除せず、`.discardFile` 枠からの離脱で解除する。
        if control == .discardFile { discardGuard = nil }
      case .armed:
        if control == .unstageFile { discardGuard = nil }
      case nil:
        break
      }
      if hovered == control { hover(nil) }
    case .pressed(let id):
      guard let control = id.base as? DiffHeaderControl else { return }
      if control == .discardFile, discardGuard == .blocking { return }
      if control == .unstageFile { discardGuard = .armed }
      onPress(control)
    }
  }

  private func updateDiscardGuard(for nextState: DiffHeaderStageState?) {
    let showsDiscard = if case .unstaged(_, canDiscard: true) = nextState { true } else { false }
    let hasUnstage =
      switch nextState {
      case .staged, .partial: true
      case .unstaged, nil: false
      }
    switch discardGuard {
    case .armed:
      if showsDiscard {
        discardGuard = .blocking
        hovered = nil
      } else if !hasUnstage {
        discardGuard = nil
      }
    case .blocking:
      if !showsDiscard { discardGuard = nil }
    case nil:
      break
    }
  }

  private func hover(_ control: DiffHeaderControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw(self)
  }
}
