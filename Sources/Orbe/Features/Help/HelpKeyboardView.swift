import AppKit
import Combine
import SwiftUI

/// キーボード物理可視化（6段配列）。点灯＝行ホバーの combo ∪ 実押下 ∪ キー絞り込み選択。
/// 使用キー（ショートカットに登場するキー）はクリックで絞り込みトグル、非使用キーは暗く非対話。
/// 実押下は表示中のみ張る NSEvent ローカルモニタで拾う（点灯と消費の規則は `HelpKeyMonitor.handle`）。
struct HelpKeyboardView: View {
  @Bindable var model: HelpModel
  let ink: HelpInk
  @Environment(\.localization) private var l10n
  @State private var keyHover: String?
  /// ローカルモニタのハンドル。表示中のみ非 nil（onAppear で張り onDisappear で外す）。
  @State private var monitor: Any?

  /// キー 1 単位の幅と間隔（コンポーネント局所定数）。
  private let unit: CGFloat = 34
  private let gap: CGFloat = 4

  var body: some View {
    // 行は左揃え（行幅は fn 行が最長で不揃い。中央揃えにしない）。
    // 行ブロックごとパネル中央に置き、キャプションはその下で中央。
    VStack(spacing: gap) {
      VStack(alignment: .leading, spacing: gap) {
        ForEach(Array(HelpCatalog.keyboard.enumerated()), id: \.offset) { rowIndex, row in
          HStack(spacing: gap) {
            ForEach(row, id: \.id) { key in
              keyCap(key, fnRow: rowIndex == 0)
            }
          }
        }
      }
      Text(l10n.string(.helpKeyboardCaption))
        .font(Font.theme.helpCaption)
        .foregroundStyle(Color.theme.textMuted)
        .opacity(0.8)
        .multilineTextAlignment(.center)
        .padding(.top, Theme.Space.hair)
    }
    .padding(.vertical, 10)
    .padding(.horizontal, Theme.Space.bar)
    .frame(maxWidth: .infinity)
    .onAppear(perform: installMonitor)
    .onDisappear(perform: removeMonitor)
    // ウィンドウが key を失ったら押下残留を全クリア（keyUp が届かないため）。
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
    ) { _ in
      model.pressed = []
    }
  }

  // MARK: - キー 1 枚

  private func keyCap(_ key: HelpCatalog.Key, fnRow: Bool) -> some View {
    let isSel = key.id == model.fkey
    let isLit = litKeys.contains(key.id)
    let usable = HelpCatalog.usedKeys.contains(key.id)
    let bottomAligned = !fnRow && HelpCatalog.bottomLabelKeys.contains(key.id)
    let shape = RoundedRectangle(cornerRadius: 5)
    return Text(key.label)
      .font(font(for: key, fnRow: fnRow))
      .lineSpacing(1)
      .multilineTextAlignment(.center)
      .foregroundStyle(textColor(isActive: isSel || isLit, usable: usable))
      .padding(.bottom, bottomAligned ? Theme.Space.tick : 0)
      .frame(
        width: (unit * key.width + gap * (key.width - 1)).rounded(),
        height: fnRow ? 18 : 30,
        alignment: bottomAligned ? .bottom : .center
      )
      .background(
        shape.fill(
          isSel || isLit
            ? Color.theme.accentPrimary.opacity(0.3)
            : usable ? ink.surface(0.06) : ink.surface(0.03))
      )
      // 非点灯時の inset 0 -1px（キー下端の落ち影）。角丸内に収める。
      .overlay(alignment: .bottom) {
        if !(isSel || isLit) {
          keycapShadow.frame(height: 1).clipShape(shape)
        }
      }
      .overlay(shape.strokeBorder(borderColor(isSel: isSel, isLit: isLit, id: key.id)))
      .shadow(
        color: isSel || isLit ? Color.theme.accentPrimary.opacity(0.4) : .clear, radius: 7
      )
      .contentShape(shape)
      .onTapGesture {
        guard usable else { return }
        model.fkey = model.fkey == key.id ? nil : key.id
      }
      .onHover { entered in
        if entered {
          keyHover = key.id
        } else if keyHover == key.id {
          keyHover = nil
        }
      }
      .animation(
        .linear(duration: Theme.Motion.quick),
        value: [isSel, isLit, keyHover == key.id])
  }

  /// 点灯集合＝行ホバーの combo ∪ 実押下。
  private var litKeys: Set<String> {
    Set(model.hoverRow?.combo ?? []).union(model.pressed)
  }

  private func font(for key: HelpCatalog.Key, fnRow: Bool) -> Font {
    if fnRow { return Font.theme.helpKeyFn }
    if key.id == "ud" { return Font.theme.helpKeyArrow }
    return Font.theme.meta
  }

  private func textColor(isActive: Bool, usable: Bool) -> Color {
    if isActive { return Color.theme.textPrimary }
    return usable ? Color.theme.kbKeyText : Color.theme.kbKeyMutedText
  }

  private func borderColor(isSel: Bool, isLit: Bool, id: String) -> Color {
    if isSel { return Color.theme.accentPrimary.opacity(0.85) }
    if isLit { return Color.theme.accentPrimary.opacity(0.6) }
    if keyHover == id { return Color.theme.accentPrimary.opacity(0.5) }
    return ink.border(0.1)
  }

  /// キー下端の inset 影色（dark=黒 / light=紫灰）。
  private var keycapShadow: Color {
    ink.dark
      ? Color.black.opacity(0.25)
      : Color(red: 90 / 255, green: 70 / 255, blue: 150 / 255).opacity(0.12)
  }

  // MARK: - 実押下の NSEvent ローカルモニタ

  /// keyDown/keyUp/flagsChanged を表示中のみ購読する。
  private func installMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(
      matching: [.keyDown, .keyUp, .flagsChanged]
    ) { event in
      HelpKeyMonitor.handle(event, model: model)
    }
  }

  private func removeMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    model.pressed = []
  }
}

/// ヘルプ表示中のキーの受け手。NSEvent をキー id へ解決して点灯に反映し、検索欄へ渡すかを決める。
enum HelpKeyMonitor {
  /// 押下を `model.pressed` へ反映し、既定の経路へ渡すイベントを返す（消費するなら nil）。
  /// 変換中は試し押しの組み合わせ（`HelpCatalog.isTrialCombo`）を点灯させない。点灯させると行に一致し、
  /// 該当行を見せるために検索語や絞り込みが変わって、変換中の欄と食い違う。
  /// リピートは新しい打鍵として扱わない。点灯させず、押し始めを消費していれば、修飾キーが変わった後も消費する。
  /// 新しい打鍵として扱うと、修飾キーの変化で消灯したキーが戻って別の行に一致する。また、⌃C の ⌃ を先に離しただけで c が
  /// 検索欄に入る。
  static func handle(_ event: NSEvent, model: HelpModel) -> NSEvent? {
    switch event.type {
    case .keyDown:
      let composing = IMEComposition.composingTextView(in: event.window) != nil
      let consumes = consumesKeyDown(event, composing: composing)
      if event.isARepeat { return consumes || model.pressConsumed ? nil : event }
      model.pressConsumed = consumes
      if !(composing && isTrialPress(event)), let id = keyID(for: event) {
        model.pressed.insert(id)
      }
      if consumes { return nil }
    case .keyUp:
      if let id = keyID(for: event) { model.pressed.remove(id) }
    case .flagsChanged:
      model.pressed = syncingModifiers(model.pressed, with: event)
    default:
      break
    }
    return event
  }

  /// ヘルプ表示中に消費する keyDown か。⌘ 併用はメニュー keyEquivalent（⌘Q 終了・⌘⌥H 等）まで
  /// 含めて実動作を抑止し点灯にだけ使う。
  /// 例外は ⌘H のみで、閉じ経路（`ChromeHostingView.performKeyEquivalent` →
  /// `handleWindowKeyCommand` のトグル特例）と同一の判定により素通しする。
  /// ⌘ の無い打鍵は、試し押しの組み合わせだけを消費する。検索欄へ渡すと、⌃O は検索語を改行に置き換え、⌥↑ は
  /// 選択を外すため。変換中は入力メソッドのキーなので渡す。
  static func consumesKeyDown(_ event: NSEvent, composing: Bool) -> Bool {
    guard event.modifierFlags.contains(.command) else {
      return !composing && isTrialPress(event)
    }
    return Keybindings.chromeAction(for: event) != .toggleHelp
  }

  /// 試し押しの組み合わせの打鍵か。`fn` は含めない（矢印キーの打鍵には、fn を押していなくても `.function` が付く）。
  private static func isTrialPress(_ event: NSEvent) -> Bool {
    guard let key = keyID(for: event) else { return false }
    let modifiers: [(flag: NSEvent.ModifierFlags, id: String)] = [
      (.command, "cmd"), (.shift, "shift"), (.option, "opt"), (.control, "ctrl"),
    ]
    let held = modifiers.filter { event.modifierFlags.contains($0.flag) }.map(\.id)
    return HelpCatalog.isTrialCombo(Set(held + [key]))
  }

  /// keyDown/keyUp → キー id。可視化対象外（F キー・未知文字）は nil。↑↓ は `ud` に合流。
  static func keyID(for event: NSEvent) -> String? {
    if let special = event.specialKey {
      switch special {
      case .tab, .backTab: return "tab"
      case .carriageReturn, .enter, .newline: return "return"
      case .delete, .backspace, .deleteForward: return "delete"
      case .leftArrow: return "left"
      case .rightArrow: return "right"
      case .upArrow, .downArrow: return "ud"
      default: return nil
      }
    }
    // charactersIgnoringModifiers の 1 文字でキー id を解決する（修飾キー自体は flagsChanged が担う）。
    guard let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first else {
      return nil
    }
    if scalar.value == 0x1b { return "esc" }
    if scalar.value == 0x20 { return "space" }
    var s = String(Character(scalar)).lowercased()
    // charactersIgnoringModifiers は Shift だけは反映するため、⇧ 併用の記号は shift 後の文字で
    // 届く（⌘⇧] は "}"）。base キーへ戻さないと ⌘⇧] 等の点灯・行一致が成立しないため、
    // US 配列対応表で戻す（物理可視化が ANSI 配列である近似と同等）。
    if let base = shiftedSymbols[s] { s = base }
    guard "abcdefghijklmnopqrstuvwxyz0123456789`-=[];',./\\".contains(s) else { return nil }
    return s
  }

  /// US 配列の ⇧ 記号 → base キー（`shiftedSymbols["}"] == "]"`）。
  private static let shiftedSymbols: [String: String] = [
    "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7",
    "*": "8", "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\",
    ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/",
  ]

  /// 修飾キーの押下集合を flagsChanged で同期する（左右を device マスクで区別。ctrl は左右とも
  /// 物理配列の単一 `ctrl` へ合流）。修飾キーが変わったら、非修飾キーを落とす。残すと、打鍵が無くても別の組み合わせに
  /// 一致する（文字を打った直後の ⌃、⌘⌥↑ の ⌥ を先に離した ⌘↑）。⌘ の押下中に離したキーの残留（macOS は keyUp を
  /// 配らない）も、これで消える。
  static func syncingModifiers(_ pressed: Set<String>, with event: NSEvent) -> Set<String> {
    var next = pressed
    let raw = event.modifierFlags.rawValue
    let device: [(id: String, mask: UInt)] = [
      ("cmd", 0x0008), ("rcmd", 0x0010),  // NX_DEVICEL/RCMDKEYMASK
      ("shift", 0x0002), ("rshift", 0x0004),  // NX_DEVICEL/RSHIFTKEYMASK
      ("opt", 0x0020), ("ropt", 0x0040),  // NX_DEVICEL/RALTKEYMASK
      ("ctrl", 0x0001 | 0x2000),  // NX_DEVICEL/RCTLKEYMASK（配列は単一 ctrl）
    ]
    for entry in device {
      if raw & entry.mask != 0 { next.insert(entry.id) } else { next.remove(entry.id) }
    }
    if event.modifierFlags.contains(.function) { next.insert("fn") } else { next.remove("fn") }
    return next.filter { HelpCatalog.modifierKeys.contains($0) }
  }
}
