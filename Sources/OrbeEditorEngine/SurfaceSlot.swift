import AppKit
import Metal
import OrbeEditorCore
import os

/// 面 1 つぶんの描画スレッドの持ち物（組版のキャッシュ・ミニマップ・コマの組み立て・絵の差し込み）。描画先・刻み・コマを
/// 描くかの覚えは、面が載る置き場の持ち物（→ `PlaceSlot`）。
final class SurfaceSlot {
  let id: Int
  let material: MaterialBox
  /// 最後に描いたミニマップの配置（main が押下を解く）。
  let placement: MinimapPlacementBox
  let config: SurfaceConfig
  let lines = LineLayoutCache()
  let minimapCells = MinimapCells()
  let rulerRows = RulerRows()
  let motion = OverviewMotion()
  /// 最後に描いたミニマップの配置（次のコマの揺れ止め）と、その前のコマからミニマップの描き始めの行が動いた数。
  var minimapPlacement: MinimapLayout?
  private var minimapMotion = 0
  /// ミニマップの字形の表（倍率ごと）と、装飾を組として描く画面外の 1 枚。
  var minimapSheet: (scale: Int, texture: MTLTexture)?
  var minimapLayer: MTLTexture?
  let builder = FrameBuilder()
  /// 絵の差し込みを描く持ち物。
  let zones: ZoneResources
  /// 最後に描いたコマの材料の版。
  var drawnMaterial = -1
  /// 解いた横の「見えるところまで」の通し番号。
  var revealed = 0

  init(id: Int, boxes: SurfaceBoxes, config: SurfaceConfig, device: MTLDevice) {
    self.id = id
    zones = ZoneResources(device: device)
    material = boxes.material
    placement = boxes.placement
    self.config = config
  }

  /// 引き取った材料の、まだ受け取っていない変わった行を受け取り、それより前の版に組む位置を置き場のスクロールの箱 `scroll`
  /// から手放す。打鍵の時刻は置き場が受け取る。
  func receive(_ material: FrameMaterial, scroll: ScrollBox) {
    scroll.taken(material: material.revision)
    lines.receive(material.rowEdits)
    minimapCells.receive(material.rowEdits, rows: material.rows)
    rulerRows.receive(material.rowEdits)
  }

  /// 1 コマを組み、描いたミニマップの配置を覚えて main へ渡す。`scroll` はこのコマの位置とその範囲と、横の範囲の基準を
  /// 取り直した回数、`moment` はこのコマでキャレットを描くかとコマの時刻、`target` は描く先の大きさ（px）とアトラス。
  func build(
    _ material: FrameMaterial,
    scroll: FrameScroll,
    moment: (caretVisible: Bool, time: Double),
    target: (pixels: (width: Int, height: Int), atlas: GlyphAtlas), fonts: FontRegistry
  ) {
    builder.build(
      FrameBuilder.Source(
        material: material, position: scroll.position, limits: scroll.limits,
        caretVisible: moment.caretVisible, pixels: target.pixels, atlas: target.atlas,
        config: config,
        minimapCells: minimapCells, rulerRows: rulerRows, motion: motion, time: moment.time,
        baselines: scroll.baselines, previousPlacement: minimapPlacement, zones: zones),
      cache: lines, fonts: fonts)
    if let previous = minimapPlacement, let placement = builder.minimap.placement {
      minimapMotion = placement.startLine - previous.startLine
    }
    minimapPlacement = builder.minimap.placement
    placement.write(builder.minimap.placement)
  }
}

extension SurfaceSlot {
  /// コマを出した後で、ミニマップが動いた向きに、次のコマが要りそうなチャンクを先に作る（→
  /// `MinimapCells.prefetch`）。
  func prefetchMinimap(_ material: FrameMaterial) {
    guard minimapMotion != 0, let content = material.content, let placement = minimapPlacement
    else { return }
    minimapCells.prefetch(
      placement.lines, motion: minimapMotion, text: content.text, roles: content.roles,
      rows: material.rows)
  }
}

/// コマに描く位置とその範囲と、横の範囲の基準を取り直した回数。
struct FrameScroll {
  var position: SIMD2<Double>
  var limits: ScrollPhysics.Limits
  var baselines: Int
}

/// main と描画スレッドの間の、面ごとの箱——描く材料・最後に描いたミニマップの配置。
struct SurfaceBoxes: Sendable {
  let material: MaterialBox
  let placement: MinimapPlacementBox
}

/// 最後に描いたミニマップの配置（描画スレッド → main）。配置は揺れ止めの前回の配置に依るので、main はミニマップの押下と
/// 帯のドラッグの起点を、描いたとおりのこの配置で解く（待たない。VS Code も最後に描いた配置で解く）。
final class MinimapPlacementBox: Sendable {
  private let state = OSAllocatedUnfairLock<MinimapLayout?>(initialState: nil)

  func write(_ placement: MinimapLayout?) { state.withLock { $0 = placement } }

  func read() -> MinimapLayout? { state.withLock { $0 } }
}
