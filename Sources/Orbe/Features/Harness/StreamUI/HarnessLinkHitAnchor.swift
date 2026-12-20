import AppKit
import Observation
import SwiftUI

/// `TextRenderer` 描画時に採取する 1 行分のリンクヒット矩形（`Text.Layout` の flipped ローカル座標）。
struct HarnessLinkHitRect: Equatable {
  let linkGroupId: Int
  let url: URL
  let rect: CGRect
}

/// ブロックごとのリンクヒット矩形の非観測保持先（`TextRenderer.draw` から安全に書き換える）。
@MainActor final class HarnessLinkHitStorage {
  private(set) var rects: [HarnessLinkHitRect] = []
  var onRectsUpdated: (() -> Void)?

  func replace(_ next: [HarnessLinkHitRect]) {
    guard next != rects else { return }
    rects = next
    onRectsUpdated?()
  }

  func hitTest(_ point: CGPoint) -> HarnessLinkHitRect? {
    rects.first { $0.rect.contains(point) }
  }
}

/// 対象インラインブロック末端だけが購読する極小ホバー状態（他ブロックや `buildMergedText` を再評価させない）。
@MainActor @Observable final class HarnessLinkHoverItemState {
  var hoveredLinkGroupId: Int?
}

/// `.padding` 内側で `Text.Layout` と原点を一致させる透明・非対話ヒットアンカー。
final class HarnessLinkHitAnchorView: NSView {
  let storage: HarnessLinkHitStorage
  let itemState: HarnessLinkHoverItemState
  weak var controller: HarnessLinkHoverController?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  init(
    storage: HarnessLinkHitStorage,
    itemState: HarnessLinkHoverItemState,
    controller: HarnessLinkHoverController?
  ) {
    self.storage = storage
    self.itemState = itemState
    self.controller = controller
    super.init(frame: .zero)
  }

  required init?(coder: NSCoder) { fatalError("not supported") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      controller?.anchorDidDetach(self)
    }
  }
}

/// リンクを含む `HarnessMarkdownInlineTextView` にだけ添えるヒット矩形アンカー。
struct HarnessLinkHitAnchor: NSViewRepresentable {
  let storage: HarnessLinkHitStorage
  let itemState: HarnessLinkHoverItemState
  let controller: HarnessLinkHoverController

  func makeCoordinator() -> Coordinator {
    Coordinator(controller: controller)
  }

  func makeNSView(context: Context) -> HarnessLinkHitAnchorView {
    let view = HarnessLinkHitAnchorView(
      storage: storage, itemState: itemState, controller: controller)
    controller.register(view)
    return view
  }

  func updateNSView(_ nsView: HarnessLinkHitAnchorView, context: Context) {
    if context.coordinator.controller !== controller {
      context.coordinator.controller?.unregister(nsView)
      context.coordinator.controller = controller
      nsView.controller = controller
      controller.register(nsView)
    }
  }

  static func dismantleNSView(
    _ nsView: HarnessLinkHitAnchorView,
    coordinator: Coordinator
  ) {
    nsView.storage.onRectsUpdated = nil
    nsView.storage.replace([])
    nsView.itemState.hoveredLinkGroupId = nil
    coordinator.controller?.unregister(nsView)
  }

  final class Coordinator {
    weak var controller: HarnessLinkHoverController?

    init(controller: HarnessLinkHoverController) {
      self.controller = controller
    }
  }
}

private struct HarnessLinkHoverControllerKey: EnvironmentKey {
  static let defaultValue: HarnessLinkHoverController? = nil
}

extension EnvironmentValues {
  var harnessLinkHoverController: HarnessLinkHoverController? {
    get { self[HarnessLinkHoverControllerKey.self] }
    set { self[HarnessLinkHoverControllerKey.self] = newValue }
  }
}
