import AppKit
import Observation
import SwiftUI

/// `LinkHoverCanvas` が購読する確定済みの描画状態。生ポインタは含めない（差分ゲート越しの実変化時のみ更新）。
@MainActor @Observable final class LinkHoverModel {
  var display: LinkHoverDisplay?
  var corner: LinkHoverPlacement.Corner = .bottomLeft
  var maxWidth: CGFloat = 0
}

/// 端末・エディター共通のリンクホバー URL プレビューを載せる全面非対話オーバーレイ（非 flipped 座標系）。
/// AppKit 側で `hitTest` を `nil` に遮断し、内部 `NSVisualEffectView` によるポインタ・クリック干渉を構造的に防ぐ。
/// 外部入力は窓座標（`windowPoint`）に統一し、`recomputeLayout` のたびに最新のローカル座標・幅・トースト重複を導出する。
@MainActor final class LinkHoverOverlay: NSView {
  let model = LinkHoverModel()
  private let host: NSHostingView<LinkHoverCanvas>
  private weak var updateState: UpdateState?

  private var rawURL: String?
  private var cachedParsed: LinkHoverFormatter.Parsed?
  private var cachedEstimatedWidth: CGFloat = 0
  private var windowPoint: NSPoint = .zero
  private var topTrailingReserved: CGFloat = 0
  private var lastPlacement: LinkHoverPlacement.Result?
  private var lastLayoutBoundsSize: CGSize = .zero
  private var lastFrameInWindow: NSRect = .null

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override var acceptsFirstResponder: Bool { false }

  init(translucency: ChromeTranslucency, updateState: UpdateState?) {
    self.updateState = updateState
    let canvas = LinkHoverCanvas(
      model: model, translucency: translucency, updateState: updateState)
    host = NSHostingView(rootView: canvas)
    super.init(frame: .zero)

    wantsLayer = true
    layer?.isOpaque = false
    host.wantsLayer = true
    host.layer?.isOpaque = false
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    host.frame = bounds
    addSubview(host)

    host.rootView = LinkHoverCanvas(
      model: model, translucency: translucency, updateState: updateState
    ) { [weak self] visible in
      self?.recomputeLayout(toastVisible: visible)
    }
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func layout() {
    super.layout()
    if host.frame != bounds { host.frame = bounds }
    recomputeLayoutIfGeometryChanged()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if host.frame != bounds { host.frame = bounds }
    recomputeLayoutIfGeometryChanged()
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    recomputeLayoutIfGeometryChanged()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    recomputeLayoutIfGeometryChanged()
  }

  func update(url: String, windowPoint: NSPoint) {
    let urlChanged = url != rawURL
    if urlChanged {
      rawURL = url
      let parsed = LinkHoverFormatter.parse(url)
      cachedParsed = parsed
      cachedEstimatedWidth = LinkHoverFormatter.estimatedChipWidth(for: parsed)
      lastPlacement = nil
    }
    self.windowPoint = windowPoint
    recomputeLayout(toastVisible: updateState?.toastVisible ?? false)
  }

  func updatePointer(windowPoint: NSPoint) {
    self.windowPoint = windowPoint
    recomputeLayout(toastVisible: updateState?.toastVisible ?? false)
  }

  func updateTopTrailingReserved(_ reserved: CGFloat) {
    guard reserved != topTrailingReserved else { return }
    topTrailingReserved = reserved
    recomputeLayout(toastVisible: updateState?.toastVisible ?? false)
  }

  func clear() {
    rawURL = nil
    cachedParsed = nil
    cachedEstimatedWidth = 0
    lastPlacement = nil
    lastLayoutBoundsSize = .zero
    lastFrameInWindow = .null
    if model.display != nil { model.display = nil }
  }

  private func recomputeLayoutIfGeometryChanged() {
    guard cachedParsed != nil else { return }
    let frameInWindow = window != nil ? convert(bounds, to: nil) : frame
    guard bounds.size != lastLayoutBoundsSize || frameInWindow != lastFrameInWindow else { return }
    recomputeLayout(toastVisible: updateState?.toastVisible ?? false)
  }

  private func recomputeLayout(toastVisible: Bool) {
    guard let cachedParsed else {
      if model.display != nil { model.display = nil }
      return
    }
    let currentFrameInWindow = window != nil ? convert(bounds, to: nil) : frame
    lastLayoutBoundsSize = bounds.size
    lastFrameInWindow = currentFrameInWindow

    let localPoint = window != nil ? convert(windowPoint, from: nil) : windowPoint
    let toastOverlaps =
      toastVisible
      && (window == nil || currentFrameInWindow.minY < UpdateToastView.linkHoverClearanceHeight)
    let bottomTrailingReserved = toastOverlaps ? UpdateToastView.linkHoverReservedTrailing : 0
    let placement = LinkHoverPlacement.resolve(
      pointer: localPoint,
      viewportSize: bounds.size,
      estimatedChipWidth: cachedEstimatedWidth,
      bottomTrailingReserved: bottomTrailingReserved,
      topTrailingReserved: topTrailingReserved)
    if placement == lastPlacement, model.display != nil { return }
    lastPlacement = placement

    let maxTextWidth = max(0, placement.maxWidth - LinkHoverPlacement.horizontalChrome)
    let fitted = LinkHoverFormatter.fitted(cachedParsed, maxTextWidth: maxTextWidth)
    if model.display != fitted { model.display = fitted }
    if model.corner != placement.corner { model.corner = placement.corner }
    if model.maxWidth != placement.maxWidth { model.maxWidth = placement.maxWidth }
  }
}

/// 対象ビューポート全面の中で確定済みの隅へチップを 0ms 即時配置するキャンバス。
struct LinkHoverCanvas: View {
  var model: LinkHoverModel
  var translucency = ChromeTranslucency()
  var updateState: UpdateState?
  var onToastVisibilityChange: ((Bool) -> Void)?

  var body: some View {
    ZStack(alignment: alignment(for: model.corner)) {
      Color.clear
      if let display = model.display, !display.runs.isEmpty, model.maxWidth > 0 {
        LinkHoverChip(display: display, maxWidth: model.maxWidth)
          .padding(LinkHoverPlacement.inset)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .transaction { $0.animation = nil }
    .environment(\.chromeTranslucency, translucency)
    .onChange(of: updateState?.toastVisible ?? false) { _, visible in
      onToastVisibilityChange?(visible)
    }
  }

  private func alignment(for corner: LinkHoverPlacement.Corner) -> Alignment {
    switch corner {
    case .bottomLeft: .bottomLeading
    case .bottomRight: .bottomTrailing
    case .topLeft: .topLeading
    }
  }
}

/// 浮遊フロストガラス・チップ。`GlassPanel(.popup)`・2 トーン・`\u{XXXX}` 強調・LTR 固定。
struct LinkHoverChip: View {
  let display: LinkHoverDisplay
  let maxWidth: CGFloat

  var body: some View {
    MaxWidthLayout(maxWidth: maxWidth) {
      GlassPanel(
        level: .popup,
        cornerRadius: LinkHoverPlacement.cornerRadius,
        elevationOverride: .subtle,
        borderColor: display.hasUnsafe ? Color.theme.conflictBorder : nil
      ) {
        Text(Self.attributedText(for: display))
          .lineLimit(1)
          .truncationMode(.middle)
          .environment(\.layoutDirection, .leftToRight)
          .padding(.vertical, LinkHoverPlacement.paddingVertical)
          .padding(.horizontal, LinkHoverPlacement.paddingHorizontal)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  /// 先頭 LRM（`\u{200E}`）で段落方向を LTR に固定し、通常ランは URL 構文区切りおよび省略記号ごとに
  /// LRI（`\u{2066}`）…PDI（`\u{2069}`）＋直後 LRM で隔離して強 RTL 文字混在時のコンポーネント逆転を防ぐ。
  static func attributedText(for display: LinkHoverDisplay) -> AttributedString {
    var result = AttributedString("\u{200E}")
    result.font = Font.theme.codeSmall
    for run in display.runs {
      let text = run.tone == .unsafe ? run.text : LinkHoverFormatter.bidiIsolatedText(run.text)
      var part = AttributedString(text)
      switch run.tone {
      case .primary:
        part.font = Font.theme.codeSmall
        part.foregroundColor = Color.theme.textPrimary
      case .secondary:
        part.font = Font.theme.codeSmall
        part.foregroundColor = Color.theme.textSecondary
      case .muted:
        part.font = Font.theme.codeSmall
        part.foregroundColor = Color.theme.textMuted
      case .unsafe:
        part.font = Font.theme.caption
        part.foregroundColor = Color.theme.conflict
        part.backgroundColor = Color.theme.tintConflict
      }
      result += part
    }
    return result
  }
}

/// 子の自然幅を維持しつつ、提案幅の上限だけ `maxWidth` で頭打ちにするレイアウト。
private struct MaxWidthLayout: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let cap = proposal.width.map { min($0, maxWidth) } ?? maxWidth
    return subview.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let subview = subviews.first else { return }
    subview.place(
      at: bounds.origin,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}

#if DEBUG
  enum LinkHoverFixtures {
    struct Entry: Identifiable {
      let id: String
      let label: String
      let url: String
      let maxWidth: CGFloat
    }

    static let entries: [Entry] = [
      Entry(
        id: "https",
        label: "通常 HTTPS",
        url: "https://github.com/nakashima-takeo/orbe/pull/608",
        maxWidth: 480),
      Entry(
        id: "long",
        label: "超長文 URL（中央省略・340pt）",
        url: "https://github.com/nakashima-takeo/orbe/blob/main/"
          + "Sources/Orbe/Core/Terminal/UntrustedLink.swift?plain=1&tab=readme#L140-L185",
        maxWidth: 340),
      Entry(
        id: "userinfo",
        label: "userinfo@ 偽装（実ホストのみ強調）",
        url: "https://github.com@evil.example/nakashima-takeo/orbe/pull/608",
        maxWidth: 480),
      Entry(
        id: "file",
        label: "ローカル file:// URL（380pt）",
        url:
          "file:///Users/nakashimatakeo/github/agent-harness/mock/orbe-harness.html?theme=dark#preview",
        maxWidth: 380),
      Entry(
        id: "spoof",
        label: "偽装 + Bidi 不可視文字（\\u{202E}）",
        url: "https://evil.example/github.com/login\u{202E}lmth.kcom",
        maxWidth: 480),
      Entry(
        id: "middle_unsafe",
        label: "長文省略中盤の不可視文字保護（340pt）",
        url: "https://github.com/nakashima-takeo/orbe/blob/main/"
          + "Sources/\u{202E}hidden/Core/Terminal/UntrustedLink.swift#L140",
        maxWidth: 340),
      Entry(
        id: "rtl_leading",
        label: "先頭強 RTL 文字の LTR 固定",
        url: "שלום/path/file.txt?a=1\u{200B}end",
        maxWidth: 480),
      Entry(
        id: "other_mailto",
        label: "その他 URL（mailto:）",
        url: "mailto:security@orbe.dev",
        maxWidth: 480),
      Entry(
        id: "other_path",
        label: "スキーム無しパス（正規表現検出）",
        url: "Sources/Orbe/Core/Terminal/UntrustedLink.swift",
        maxWidth: 480),
    ]

    @MainActor static func chip(url: String, maxWidth: CGFloat) -> some View {
      let parsed = LinkHoverFormatter.parse(url)
      let maxTextWidth = max(0, maxWidth - LinkHoverPlacement.horizontalChrome)
      let fitted = LinkHoverFormatter.fitted(parsed, maxTextWidth: maxTextWidth)
      return LinkHoverChip(display: fitted, maxWidth: maxWidth)
    }

    @MainActor static func gallery() -> some View {
      VStack(alignment: .leading, spacing: Theme.Space.beat) {
        ForEach(entries) { entry in
          VStack(alignment: .leading, spacing: Theme.Space.hair) {
            Text(entry.label)
              .font(Font.theme.meta)
              .foregroundStyle(Color.theme.textMuted)
            chip(url: entry.url, maxWidth: entry.maxWidth)
          }
        }
      }
      .padding(Theme.Space.phrase)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color.theme.bgBase)
      .environment(\.chromeTranslucency, ChromeTranslucency())
    }
  }

  #Preview("LinkHover — states") {
    LinkHoverFixtures.gallery()
      .frame(width: 560, height: 560)
  }
#endif
