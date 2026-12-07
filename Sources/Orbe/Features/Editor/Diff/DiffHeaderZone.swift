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
  let isPullRequest: Bool
  /// 一覧の折りたたみのトグル（畳んでいれば true。個別の差分はトグルを出さないので nil）。
  let collapsed: Bool?
  /// 上の罫線を引く（一覧の先頭でない区画、または概要の絵の直後の先頭区画）。
  let rulesTop: Bool
  let language: Language

  init(
    header: DiffFileHeader, lineCounts: GitLineCounts?, navigation: DiffHeaderNavigation?,
    unresolvedCount: Int = 0, isPullRequest: Bool, collapsed: Bool?, rulesTop: Bool,
    language: Language
  ) {
    self.header = header
    self.lineCounts = lineCounts
    self.navigation = navigation
    self.unresolvedCount = unresolvedCount
    self.isPullRequest = isPullRequest
    self.collapsed = collapsed
    self.rulesTop = rulesTop
    self.language = language
  }
}

/// 見出しの値のうち、pane がソース管理・PR のパネルの状態と、本体の表示の形（一覧か個別か）から導くもの。
struct DiffHeaderFacts: Equatable {
  let header: DiffFileHeader
  let lineCounts: GitLineCounts?
  let navigation: DiffHeaderNavigation?
  var unresolvedCount = 0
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
}

/// 差分のファイルの見出し——面の並びが区画の上端に描く絵（→ `DiffHeaderPicture`）。値は差分の並びが置き、押せる場所の
/// ホバーは見出しが持って描き直させ、押下は差分の並びへ知らせる。
@MainActor
final class DiffHeaderZone: SurfaceZone {
  /// 見出しの値（まだ導いていなければ nil。並びが絵を問うたときに `derive` で導く）。
  private(set) var value: DiffHeaderValue?
  private(set) var hovered: DiffHeaderControl?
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
    value = next
    if asked { redraw(self) }
  }

  /// 値を忘れる（近くの区画から外れた。次に絵を問われたときに導き直す）。
  func forget() {
    value = nil
    asked = false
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
      hover(id.base as? DiffHeaderControl)
    case .exited(let id):
      if hovered == id.base as? DiffHeaderControl { hover(nil) }
    case .pressed(let id):
      if let control = id.base as? DiffHeaderControl { onPress(control) }
    }
  }

  private func hover(_ control: DiffHeaderControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw(self)
  }
}
