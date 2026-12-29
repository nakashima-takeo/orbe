import AppKit
import Metal
import OrbeEditorCore
import os

final class SurfaceSlot {
  let id: Int
  let material: MaterialBox
  let placement: MinimapPlacementBox
  let config: SurfaceConfig
  let lines = LineLayoutCache()
  let minimapCells = MinimapCells()
  let rulerRows = RulerRows()
  let motion = OverviewMotion()
  var minimapPlacement: MinimapLayout?
  private var minimapMotion = 0
  var minimapSheet: (scale: Int, texture: MTLTexture)?
  var minimapLayer: MTLTexture?
  let builder = FrameBuilder()
  let zones: ZoneResources
  var drawnMaterial = -1
  var revealed = 0

  init(id: Int, boxes: SurfaceBoxes, config: SurfaceConfig, device: MTLDevice) {
    self.id = id
    zones = ZoneResources(device: device)
    material = boxes.material
    placement = boxes.placement
    self.config = config
  }

  func receive(_ material: FrameMaterial) {
    lines.receive(material.rowEdits)
    minimapCells.receive(material.rowEdits, rows: material.rows)
    rulerRows.receive(material.rowEdits)
  }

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
        reduceMotion: scroll.reduceMotion, baselines: scroll.baselines,
        previousPlacement: minimapPlacement, zones: zones),
      cache: lines, fonts: fonts)
    if let previous = minimapPlacement, let placement = builder.minimap.placement {
      minimapMotion = placement.startLine - previous.startLine
    }
    minimapPlacement = builder.minimap.placement
    placement.write(builder.minimap.placement)
  }
}

extension SurfaceSlot {
  func prefetchMinimap(_ material: FrameMaterial) {
    guard minimapMotion != 0, let content = material.content, let placement = minimapPlacement
    else { return }
    minimapCells.prefetch(
      placement.lines, motion: minimapMotion, text: content.text, roles: content.roles,
      rows: material.rows)
  }
}

struct FrameScroll {
  var position: SIMD2<Double>
  var limits: ScrollPhysics.Limits
  var baselines: Int
  var reduceMotion: Bool
}

struct SurfaceBoxes: Sendable {
  let material: MaterialBox
  let placement: MinimapPlacementBox
}

final class MinimapPlacementBox: Sendable {
  private let state = OSAllocatedUnfairLock<MinimapLayout?>(initialState: nil)

  func write(_ placement: MinimapLayout?) { state.withLock { $0 = placement } }

  func read() -> MinimapLayout? { state.withLock { $0 } }
}
