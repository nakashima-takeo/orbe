import AppKit
import Metal
import OrbeEditorCore
import QuartzCore

/// 面自身の置き場の 1 コマ——面 1 枚を描画先の全体に描く（俯瞰と上端の余白も面が描く）。
extension Renderer {
  /// 面自身の置き場の刻み。材料・スクロールの状態・点滅・動きのどれも変わらなければ描かない。
  func tickSurface(_ tick: Tick) {
    let place = tick.place
    let clock = tick.clock
    let target = tick.target
    guard let slot = place.surface else {
      pause(place, clock)
      return
    }
    let material = place.take(slot)
    guard material.visible, material.content != nil, material.palette != nil,
      material.size.width > 0, material.size.height > 0
    else {
      pause(place, clock)
      return
    }
    let caretVisible = material.primaryCaret.caretVisible(at: target)
    let changed =
      material.revision != slot.drawnMaterial || place.scroll.revision != place.drawnScroll
      || place.returning || place.atlasDirty || slot.motion.due(at: target)
    guard changed || caretVisible != place.drawnCaretVisible else {
      place.recorder.idle(at: CACurrentMediaTime())
      place.idleTicks += 1
      if place.idleTicks >= Self.idleTicksBeforePause {
        pause(
          place, clock, blinking: material.primaryCaret, after: target,
          fading: slot.motion.wakeAt)
      }
      return
    }
    place.idleTicks = 0
    let atlas = atlas(scale: material.scale, space: material.space)
    let images = slot.zones.images
    if atlas.isFull, gpuInflight == 0 { atlas.reset() }
    if images.isFull, gpuInflight == 0 { images.reset() }
    guard place.unpresented < tick.frameTarget.limit, gpuInflight < Self.gpuLimit, !atlas.isFull,
      !images.isFull, let acquired = tick.frameTarget.acquire()
    else {
      place.owed = true
      place.recorder.skipped()
      return
    }
    draw(
      place, (slot, material), into: acquired, at: target,
      Pass(pipelines: tick.pipelines, atlas: atlas))
    if !changed {
      pause(
        place, clock, blinking: material.primaryCaret, after: target, fading: slot.motion.wakeAt)
    }
  }

  /// 描くと決めたコマを組み立てて出す。
  private func draw(
    _ place: PlaceSlot, _ surface: (slot: SurfaceSlot, material: FrameMaterial),
    into acquired: AcquiredFrame, at target: Double, _ pass: Pass
  ) {
    let (slot, material) = surface
    let began = CACurrentMediaTime()
    let caretVisible = material.primaryCaret.caretVisible(at: target)
    let revealed = begin(slot, material, scroll: place.scroll)
    pass.atlas.beginFrame()
    slot.zones.images.beginFrame()
    let frame = place.scroll.frame(at: target, material: material.revision)
    let texture = acquired.texture
    slot.build(
      material,
      scroll: FrameScroll(
        position: frame.position, limits: frame.limits, baselines: place.scroll.baselines),
      moment: (caretVisible, target), target: ((texture.width, texture.height), pass.atlas),
      fonts: fonts)
    let widened = place.scroll.measured(
      longestLine: slot.builder.longestLine, version: material.content?.version)
    guard let commands = queue.makeCommandBuffer(),
      let bufferIndex = encode(
        slot.builder, into: texture, framePass(slot, material, pass), commands)
    else {
      place.owed = true
      return
    }
    slot.drawnMaterial = material.revision
    let pixels = Self.pixelSize(material)
    present(
      place,
      Drawn(
        frame: frame, target: target, began: began, caretVisible: caretVisible,
        shaped: slot.lines.shapedInFrame > 0,
        mismatch: texture.width != pixels.width || texture.height != pixels.height,
        atlasDirty: pass.atlas.isFull || slot.zones.images.isFull, moved: widened || revealed,
        fieldRevealed: slot.builder.fieldRevealed),
      commands, acquired, bufferIndex: bufferIndex)
    slot.prefetchMinimap(material)
  }

  /// 面の組版のキャッシュのコマを始める。
  func beginLines(_ slot: SurfaceSlot, _ material: FrameMaterial) {
    guard let content = material.content else { return }
    slot.lines.beginFrame(
      version: content.version, tabColumns: material.tabColumns,
      wrapWidth: material.rows.wrapping?.width)
  }

  /// コマを組み始める。取引が頼んだ横の「見えるところまで」がまだなら、区間の x が本文の列に見えるところまで横の位置を寄せる
  /// （位置か範囲が変わったら true。→ `pendingReveal`）。
  func begin(_ slot: SurfaceSlot, _ material: FrameMaterial, scroll: ScrollBox) -> Bool {
    beginLines(slot, material)
    guard let reveal = pendingReveal(slot, material) else { return false }
    return scroll.reveal(reveal.x, lineWidth: reveal.lineWidth, area: reveal.textWidth)
  }

  /// 横に見せる区間の、区間の x（本文の座標）・その行の幅・本文の列の幅。
  struct PendingReveal {
    let x: ClosedRange<Double>
    let lineWidth: Double
    let textWidth: Double
  }

  /// 取引が頼んだ横の「見えるところまで」がまだなら、済ませた印を付け、区間の行を組んで返す（組版のキャッシュのコマは
  /// 始めてあること）。区間の行はこのコマで描く行なので、組んだ結果はそのまま描くのに使う。折り返す面は横の範囲を持たない
  /// ので、横の位置を寄せない（nil）。
  func pendingReveal(_ slot: SurfaceSlot, _ material: FrameMaterial) -> PendingReveal? {
    guard let content = material.content, material.rows.wrapping == nil else { return nil }
    guard let reveal = material.reveal, reveal.serial != slot.revealed else { return nil }
    slot.revealed = reveal.serial
    let text = content.text
    let location = min(max(0, reveal.range.location), text.length)
    let end = min(max(location, NSMaxRange(reveal.range)), text.length)
    let row = text.row(containing: location)
    let start = text.lineStart(row)
    let line = slot.lines.line(
      row: row, source: { LineShaper.source(row: row, in: text).source },
      tabColumns: material.tabColumns, config: slot.config, fonts: fonts, carets: true)
    guard let carets = line.carets else { return nil }
    let x0 = Double(carets.x(location - start))
    let x1 = text.row(containing: end) == row ? Double(carets.x(end - start)) : x0
    let layout = slot.config.layout(
      size: material.size, lineCount: text.lineCount, rows: material.rows,
      arrangement: material.arrangement)
    return PendingReveal(
      x: min(x0, x1)...max(x0, x1), lineWidth: Double(line.width),
      textWidth: Double(layout.text.width))
  }
}
