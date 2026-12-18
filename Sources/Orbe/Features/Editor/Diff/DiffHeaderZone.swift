import AppKit
import OrbeEditorCore

/// 差分のファイルの見出しの見た目（変更タブのステージ操作列付きか、PR・コミット共通の右寄せ型か）。
enum DiffHeaderStyle: Equatable {
  case changes
  case review
}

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
  /// Changes 見出しのステージ状態（PR・コミット・競合・変更なしは nil）。
  var stageState: DiffHeaderStageState?
  let style: DiffHeaderStyle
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

/// 一覧と個別を行き来する部品——個別の差分の左端の戻りボタン（「一覧」「概要」「`<sha>` 一覧」）と、一覧の見出しのパス
/// （そのファイルの個別を開く）。
enum DiffHeaderNavigation: Equatable {
  enum Back: Equatable {
    case list
    case overview
    case commit(String)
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

/// 差分のファイルの見出しの持ち主（差分の並び）——見出しの値を導き、絵を描き直させ、押下を受け、誤破棄防止の監視先を答える。
@MainActor
protocol DiffHeaderZoneOwner: AnyObject {
  /// 見出し `zone` の値を導く（値の元が無ければ nil）。
  func deriveValue(of zone: DiffHeaderZone) -> DiffHeaderValue?
  /// 見出し `zone` の絵を描き直させる。
  func redraw(_ zone: DiffHeaderZone)
  /// 見出し `zone` の押せる場所 `control` が押された。
  func header(_ zone: DiffHeaderZone, didPress control: DiffHeaderControl)
  /// 見出し `zone` の押せる場所 `control` の誤破棄防止の監視先（並びが窓に載っていなければ nil）。
  func guardHost(of zone: DiffHeaderZone, for control: DiffHeaderControl)
    -> DiffHeaderZone.GuardHost?
}

/// 差分のファイルの見出し——面の並びが区画の上端に描く絵（→ `DiffHeaderPicture`）。値は持ち主（差分の並び）が置き、押せる
/// 場所のホバーは見出しが持って持ち主に描き直させ、押下は持ち主へ知らせる。
@MainActor
final class DiffHeaderZone: SurfaceZone {
  /// 誤破棄防止の監視先（載せている窓・view・対象ボタンの view 座標矩形）。
  struct GuardHost {
    let window: NSWindow
    let view: NSView
    let viewFrame: CGRect
  }

  /// `−`（`.unstageFile`）押下直後に同一スロットへ出現する `↶`（`.discardFile`）の連続押下誤破棄を防ぐ守り。
  /// `.armed`: `.unstageFile` を押した直後（まだ `.discardFile` へ差し替わっていない）。
  /// `.awaitingSyncEnter`: 同一スロットの `.discardFile` へ差し替えた直後の描き直しの中で同期 `.entered(.discardFile)` を待っている間。
  /// `.blocking`: 同期 `.entered(.discardFile)` で確定した抑止中（解除条件までホバー強調・押下を抑止しポインタ形を `.arrow` にする）。
  private enum DiscardGuard: Equatable {
    case armed(slot: Int)
    case awaitingSyncEnter(slot: Int)
    case blocking(slot: Int)
  }

  /// 見出しのファイルの識別と、値・描き直し・押下・誤破棄防止の監視先を委ねる持ち主。
  let key: EditorDiff.Key
  weak var owner: (any DiffHeaderZoneOwner)?
  /// 見出しの値（まだ導いていなければ nil。並びが絵を問うたときに持ち主に導かせる）。
  private(set) var value: DiffHeaderValue?
  private(set) var hovered: DiffHeaderControl?
  /// ポインタが現在乗っている押せる場所（抑止中でも `.discardFile` 在枠を追跡し、キー・ホイール解除時にホバーを復帰させる）。
  private var pointerControl: DiffHeaderControl?
  private var discardGuard: DiscardGuard?
  private(set) var guardWatcher: DiscardGuardWatcher?
  /// 並びが絵を問うた（並びが絵を持っている。値を導けず空の絵を返したときも）。
  private var asked = false

  init(key: EditorDiff.Key, owner: any DiffHeaderZoneOwner) {
    self.key = key
    self.owner = owner
  }

  /// 値を `next` にする。並びが絵を問うたことのある見出しで値が変われば描き直させる。
  func update(_ next: DiffHeaderValue?) {
    guard next != value else { return }
    let waitingSyncEnter = advanceDiscardGuard(for: next?.stageState)
    value = next
    if asked { redraw() }
    if waitingSyncEnter, case .awaitingSyncEnter = discardGuard {
      clearDiscardGuard()
      if asked { redraw() }
    }
  }

  /// 値を忘れる（近くの区画から外れた。次に絵を問われたときに導き直す）。
  func forget() {
    clearDiscardGuard()
    value = nil
    asked = false
    hovered = nil
    pointerControl = nil
  }

  /// 並びが本体から外れる・非表示になるときに誤破棄防止の監視を終了する。
  func cancelDiscardGuard() {
    guard discardGuard != nil else { return }
    releaseDiscardGuard(restoreHover: false)
  }

  func picture(width: CGFloat) -> ZonePicture {
    asked = true
    if value == nil { value = owner?.deriveValue(of: self) }
    guard let value else { return ZonePicture(height: Theme.Layout.editorDiffHeader) }
    return DiffHeaderPicture.compose(
      value, hovered: hovered, width: width, discardBlocked: isDiscardBlocked)
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered(let id):
      handleEntered(id.base as? DiffHeaderControl)
    case .exited(let id):
      handleExited(id.base as? DiffHeaderControl)
    case .pressed(let id):
      guard let control = id.base as? DiffHeaderControl else { return }
      if control == .discardFile, isDiscardBlocked { return }
      if control == .unstageFile, let slot = Self.unstageSlot(for: value?.stageState) {
        discardGuard = .armed(slot: slot)
        installGuardWatcher()
      }
      owner?.header(self, didPress: control)
    }
  }

  private var isDiscardBlocked: Bool {
    switch discardGuard {
    case .awaitingSyncEnter, .blocking: true
    case .armed, nil: false
    }
  }

  private var activeGuardControl: DiffHeaderControl? {
    switch discardGuard {
    case .armed: .unstageFile
    case .awaitingSyncEnter, .blocking: .discardFile
    case nil: nil
    }
  }

  private func handleEntered(_ control: DiffHeaderControl?) {
    pointerControl = control
    switch discardGuard {
    case .awaitingSyncEnter(let slot):
      if control == .discardFile {
        discardGuard = .blocking(slot: slot)
        installGuardWatcher()
        hover(nil)
        return
      }
      clearDiscardGuard()
    case .blocking:
      if control == .discardFile {
        hover(nil)
        return
      }
      releaseDiscardGuard(restoreHover: false)
    case .armed:
      if control != .unstageFile { clearDiscardGuard() }
    case nil:
      break
    }
    hover(control)
  }

  private func handleExited(_ control: DiffHeaderControl?) {
    if pointerControl == control { pointerControl = nil }
    switch discardGuard {
    case .awaitingSyncEnter:
      // 描き直しの中の同期遷移中 `.exited(.unstageFile)` は直後の `.entered(.discardFile)` を待つ。
      if control != .unstageFile { clearDiscardGuard() }
    case .blocking:
      releaseDiscardGuard(restoreHover: false)
    case .armed:
      if control == .unstageFile { clearDiscardGuard() }
    case nil:
      break
    }
    if hovered == control { hover(nil) }
  }

  private func advanceDiscardGuard(for nextState: DiffHeaderStageState?) -> Bool {
    switch discardGuard {
    case .armed(let slot):
      if Self.discardSlot(for: nextState) == slot {
        discardGuard = .awaitingSyncEnter(slot: slot)
        hovered = nil
        return true
      }
      if Self.unstageSlot(for: nextState) != slot { clearDiscardGuard() }
      return false
    case .awaitingSyncEnter:
      clearDiscardGuard()
      return false
    case .blocking(let slot):
      if Self.discardSlot(for: nextState) != slot { clearDiscardGuard() }
      return false
    case nil:
      return false
    }
  }

  private func installGuardWatcher() {
    guard let control = activeGuardControl, let host = guardHost(for: control) else { return }
    if guardWatcher?.window === host.window { return }
    guardWatcher?.end()
    guardWatcher = DiscardGuardWatcher(
      window: host.window,
      isInside: { [weak self] event in self?.isInsideGuardedButton(event) ?? false },
      swallowsInsideDown: { [weak self] in self?.isDiscardBlocked ?? false },
      onEnd: { [weak self] restoreHover in self?.releaseDiscardGuard(restoreHover: restoreHover) })
  }

  private func isInsideGuardedButton(_ event: NSEvent) -> Bool {
    guard let control = activeGuardControl, let host = guardHost(for: control),
      host.window === event.window, host.view.window === host.window
    else { return false }
    guard
      host.window.contentView?.hitTest(event.locationInWindow)?.isDescendant(of: host.view) == true
    else { return false }
    let viewPoint = host.view.convert(event.locationInWindow, from: nil)
    return host.viewFrame.contains(viewPoint)
  }

  private func clearDiscardGuard() {
    guardWatcher?.end()
    guardWatcher = nil
    discardGuard = nil
  }

  private func releaseDiscardGuard(restoreHover: Bool) {
    let wasBlocked = isDiscardBlocked
    clearDiscardGuard()
    var needsRedraw = wasBlocked
    if restoreHover, wasBlocked, pointerControl == .discardFile, hovered != .discardFile {
      hovered = .discardFile
      needsRedraw = true
    }
    if needsRedraw, asked { redraw() }
  }

  /// 右端区切り線の手前で `.unstageFile` が占めるスロット番号（右から 0 始まり）。
  private static func unstageSlot(for state: DiffHeaderStageState?) -> Int? {
    switch state {
    case .staged: 0
    case .partial(_, let canStage): canStage ? 1 : 0
    case .unstaged, nil: nil
    }
  }

  /// 右端区切り線の手前で `.discardFile` が占めるスロット番号（右から 0 始まり）。
  private static func discardSlot(for state: DiffHeaderStageState?) -> Int? {
    if case .unstaged(let canStage, canDiscard: true) = state {
      return canStage ? 1 : 0
    }
    return nil
  }

  private func hover(_ control: DiffHeaderControl?) {
    guard hovered != control else { return }
    hovered = control
    redraw()
  }

  private func redraw() {
    owner?.redraw(self)
  }

  private func guardHost(for control: DiffHeaderControl) -> GuardHost? {
    owner?.guardHost(of: self, for: control)
  }
}

/// 見出し誤破棄防止の窓イベント監視——左列 `RowListPressGuard` と同じく、枠外離脱・枠外押下・キー・ホイール・窓非アクティブで解除し、
/// 抑止中の枠内押下は消費して下層への通り抜けを防ぐ。
@MainActor
final class DiscardGuardWatcher {
  static let monitoredEvents: NSEvent.EventTypeMask = [
    .leftMouseDown, .mouseMoved, .leftMouseDragged, .mouseEntered, .mouseExited, .keyDown,
    .scrollWheel,
  ]

  private(set) weak var window: NSWindow?
  private let isInside: (NSEvent) -> Bool
  private let swallowsInsideDown: () -> Bool
  private let onEnd: (_ restoreHover: Bool) -> Void
  private var monitor: Any?
  private var resignObserver: NSObjectProtocol?

  init(
    window: NSWindow,
    isInside: @escaping (NSEvent) -> Bool,
    swallowsInsideDown: @escaping () -> Bool,
    onEnd: @escaping (_ restoreHover: Bool) -> Void
  ) {
    self.window = window
    self.isInside = isInside
    self.swallowsInsideDown = swallowsInsideDown
    self.onEnd = onEnd
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: Self.monitoredEvents
    ) { [weak self] event in
      MainActor.assumeIsolated { self.map { $0.handle(event) } ?? event }
    }
    resignObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didResignKeyNotification, object: window, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.finish(restoreHover: false) }
    }
  }

  deinit {
    MainActor.assumeIsolated { end() }
  }

  func end() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    resignObserver = nil
  }

  private func finish(restoreHover: Bool) {
    guard monitor != nil || resignObserver != nil else { return }
    end()
    onEnd(restoreHover)
  }

  @discardableResult
  func handle(_ event: NSEvent) -> NSEvent? {
    guard let window, event.window === window else { return event }
    return handleInWindow(event)
  }

  /// 監視対象の窓に届いたイベントを処理し、消費する場合は nil を返す。
  @discardableResult
  func handleInWindow(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .keyDown, .scrollWheel:
      finish(restoreHover: true)
      return event
    case .leftMouseDown:
      guard isInside(event) else {
        finish(restoreHover: false)
        return event
      }
      return swallowsInsideDown() ? nil : event
    case .mouseMoved, .leftMouseDragged, .mouseEntered, .mouseExited:
      if !isInside(event) { finish(restoreHover: false) }
      return event
    default:
      return event
    }
  }
}
