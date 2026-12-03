import AppKit
import Metal
import OrbeEditorCore
import QuartzCore

/// 面の並びの置き場の 1 コマ。置き場の鍵の中で、置き場の材料を読み、このコマの位置を読み、載っている全部の面の材料から
/// 区画の高さを読み、見えている区画の面の材料を引き取る——1 コマが読む高さと材料の組は、main の 1 回の出す前か後のどちらかに
/// 揃う。面はそれぞれの区画の矩形に切り取り、同じ符号化に積んで 1 回で出す。
extension Renderer {
  /// 並びの 1 コマに描く面 1 つ——面の描画スレッド側の持ち物（→ `SurfaceSlot`）・引き取った材料・区画の上端（pt）・
  /// 切り取る縦の範囲（pt。view の座標）。
  struct StackedSurface {
    let slot: SurfaceSlot
    let material: FrameMaterial
    let top: Double
    let clip: ClosedRange<Double>
  }

  /// 置き場の鍵の中で組んだ 1 コマの元。
  struct StackFrame {
    let material: PlaceMaterial
    let scroll: ScrollBox.Frame
    let surfaces: [StackedSurface]
  }

  /// 面の並びの置き場の刻み。置き場の材料・スクロールの状態・最後に描いた面の材料・点滅のどれも変わらなければ描かない。
  func tickStack(_ tick: Tick, _ box: PlaceBox) {
    let place = tick.place
    let clock = tick.clock
    let target = tick.target
    let material = box.read { $0 }
    guard material.visible, material.size.width > 0, material.size.height > 0 else {
      pause(place, clock)
      return
    }
    let changed = stackChanged(place, box)
    let caret = stackCaret(place)
    let caretVisible = caret?.caretVisible(at: target) ?? false
    guard changed || caretVisible != place.drawnCaretVisible else {
      place.recorder.idle(at: CACurrentMediaTime())
      place.idleTicks += 1
      if place.idleTicks >= Self.idleTicksBeforePause {
        pause(place, clock, blinking: caret, after: target)
      }
      return
    }
    place.idleTicks = 0
    let atlas = atlas(scale: material.scale, space: material.space)
    if atlas.isFull, gpuInflight == 0 { atlas.reset() }
    guard place.unpresented < tick.frameTarget.limit, gpuInflight < Self.gpuLimit,
      !atlas.isFull, let acquired = tick.frameTarget.acquire()
    else {
      place.owed = true
      place.recorder.skipped()
      return
    }
    drawStack(place, box, into: acquired, at: target, Pass(pipelines: tick.pipelines, atlas: atlas))
    if !changed { pause(place, clock, blinking: caret, after: target) }
  }

  /// 面の並びの描くと決めたコマを組み立てて出す。
  private func drawStack(
    _ place: PlaceSlot, _ box: PlaceBox, into acquired: AcquiredFrame, at target: Double,
    _ pass: Pass
  ) {
    let began = CACurrentMediaTime()
    let assembled = assemble(place, box) { material in
      place.scroll.frame(at: target, period: place.clock?.period, material: material.revision)
    }
    pass.atlas.beginFrame()
    let texture = acquired.texture
    for surface in assembled.surfaces where surface.slot.zones.images.isFull && gpuInflight == 0 {
      surface.slot.zones.images.reset()
    }
    let built = buildStack(
      assembled, baselines: place.scroll.baselines, moment: (target, false),
      target: ((texture.width, texture.height), pass.atlas))
    let widened =
      stackLongestLine(assembled.surfaces, viewport: assembled.scroll.limits.viewport.x).map {
        place.scroll.measured(longestLine: $0, version: assembled.material.revision)
      } ?? false
    guard let commands = queue.makeCommandBuffer(),
      let bufferIndex = encodeStack(
        assembled.surfaces, into: texture, scale: Double(assembled.material.scale), pass, commands)
    else {
      place.owed = true
      return
    }
    place.drawnPlace = assembled.material.revision
    place.drawnSurfaces = assembled.surfaces.map(\.slot.id)
    for surface in assembled.surfaces { surface.slot.drawnMaterial = surface.material.revision }
    let pixels = Self.pixelSize(size: assembled.material.size, scale: assembled.material.scale)
    present(
      place,
      Drawn(
        frame: assembled.scroll, target: target, began: began,
        caretVisible: built.contains(where: \.caretVisible),
        shaped: assembled.surfaces.contains { $0.slot.lines.shapedInFrame > 0 },
        mismatch: texture.width != pixels.width || texture.height != pixels.height,
        atlasDirty: pass.atlas.isFull
          || assembled.surfaces.contains { $0.slot.zones.images.isFull },
        moved: widened,
        fieldRevealed: assembled.surfaces.contains { $0.slot.builder.fieldRevealed }),
      commands, acquired, bufferIndex: bufferIndex)
  }

  /// 点滅の位相を決めるキャレット——最後に描いた面のうち、キャレットを見せている最初の面の、主のキャレット。
  func stackCaret(_ place: PlaceSlot) -> CaretMaterial? {
    place.drawnSurfaces.lazy.compactMap { self.slot($0)?.material.read().primaryCaret }
      .first(where: \.showsCaret)
  }

  /// 描くものが変わったか——置き場の材料の版・スクロールの状態・最後に描いた面の材料の版。
  func stackChanged(_ place: PlaceSlot, _ box: PlaceBox) -> Bool {
    box.revision != place.drawnPlace || place.scroll.revision != place.drawnScroll
      || place.returning || place.atlasDirty
      || place.drawnSurfaces.contains { id in
        guard let slot = slot(id) else { return true }
        return slot.material.revision != slot.drawnMaterial
      }
  }

  /// 置き場の鍵の中で、時刻 `t` のコマの元を組む。`frame` はこのコマの位置を読む（材料の版と対の位置）。
  func assemble(
    _ place: PlaceSlot, _ box: PlaceBox, frame: (PlaceMaterial) -> ScrollBox.Frame
  ) -> StackFrame {
    box.read { material in
      let scroll = frame(material)
      let geometry = StackGeometry(
        heights: material.sections.lazy.map { section in
          switch section {
          case .surface(let id): self.slot(id).map(Self.contentHeight) ?? 0
          case .space(let height): height
          }
        }, scale: Double(material.scale))
      let height = Double(material.size.height)
      let y = scroll.position.y
      var surfaces: [StackedSurface] = []
      let range = geometry.sections(from: y, to: y + height)
      for index in range {
        guard case .surface(let id) = material.sections[index], let slot = slot(id) else {
          continue
        }
        let taken = slot.material.take()
        slot.receive(taken)
        place.keystrokes += taken.keystrokes
        let top = geometry.tops[index]
        let isLast = index == material.sections.count - 1
        let bottom = isLast ? y + height : geometry.tops[index + 1]
        surfaces.append(
          StackedSurface(
            slot: slot, material: taken, top: top,
            clip: max(0, top - y)...max(0, min(height, bottom - y))))
      }
      return StackFrame(material: material, scroll: scroll, surfaces: surfaces)
    }
  }

  /// 面の区画の高さ（縦の並びの全体の高さ）。
  private static func contentHeight(_ slot: SurfaceSlot) -> Double {
    let material = slot.material.read()
    return material.rows.totalHeight(lineCount: material.content?.text.lineCount ?? 1)
  }

  /// 面ごとにコマを組む（面の中の縦の位置は、並びの位置から区画の上端を引いたもの。折り返す面は横に送らない）。`moment` は
  /// コマの時刻と、キャレットを点滅の位相に依らず描くか（撮影）、`target` は描く先の大きさ（px）とアトラス。
  func buildStack(
    _ frame: StackFrame, baselines: Int, moment: (time: Double, steady: Bool),
    target: (pixels: (width: Int, height: Int), atlas: GlyphAtlas)
  ) -> [(StackedSurface, caretVisible: Bool)] {
    frame.surfaces.map { surface in
      let material = surface.material
      beginLines(surface.slot, material)
      surface.slot.zones.images.beginFrame()
      let caret = material.primaryCaret
      let caretVisible = moment.steady ? caret.showsCaret : caret.caretVisible(at: moment.time)
      let x = material.rows.wrapping == nil ? frame.scroll.position.x : 0
      surface.slot.build(
        material,
        scroll: FrameScroll(
          position: SIMD2(x, frame.scroll.position.y - surface.top), limits: frame.scroll.limits,
          baselines: baselines),
        moment: (caretVisible, moment.time), target: target, fonts: fonts)
      return (surface, caretVisible)
    }
  }

  /// 並びの横の範囲に測った幅。折り返さない面ごとに、組んだ最も長い行の幅から、その面の本文の列の幅を引く。その最大に、
  /// 並びの見えている幅を足す——範囲の横の端で、どの面の最も長い行も右端まで見える。折り返さない面を描いていなければ nil。
  func stackLongestLine(_ surfaces: [StackedSurface], viewport: Double) -> Double? {
    surfaces.lazy.filter { $0.material.rows.wrapping == nil }
      .map { Double($0.slot.builder.longestLine) - Double($0.slot.builder.textWidth) + viewport }
      .max()
  }

  /// 面ごとに組んだコマを、それぞれの区画の矩形に切り取って 1 つの符号化に積む。
  func encodeStack(
    _ surfaces: [StackedSurface], into texture: MTLTexture, scale: Double, _ pass: Pass,
    _ commands: MTLCommandBuffer
  ) -> Int? {
    let length = surfaces.reduce(0) { $0 + $1.slot.builder.byteCount }
    guard let index = acquireBuffer(length: length) else { return nil }
    buffers[index].busy = true
    let instances = InstanceWriter(buffer: buffers[index].buffer)
    guard let encoder = beginPass(into: texture, pass, commands) else { return index }
    for surface in surfaces {
      let top = Int((surface.clip.lowerBound * scale).rounded())
      let bottom = Int((surface.clip.upperBound * scale).rounded())
      encodeLayers(
        surface.slot.builder, instances, encoder,
        framePass(surface.slot, surface.material, pass),
        clip: MTLScissorRect(x: 0, y: top, width: texture.width, height: max(0, bottom - top)))
    }
    encoder.endEncoding()
    return index
  }

  /// 面の並びの置き場の時刻 `time` のコマを画面外に描いた絵（→ `snapshot`）。
  func snapshotStack(
    _ place: PlaceSlot, _ box: PlaceBox, at time: Double, pipelines: PipelineGate.Pipelines,
    background: MTLClearColor?
  ) -> CGImage? {
    let material = box.read { $0 }
    let (width, height) = Self.pixelSize(size: material.size, scale: material.scale)
    guard width > 0, height > 0, let texture = snapshotTexture(width: width, height: height),
      let commands = queue.makeCommandBuffer()
    else { return nil }
    let atlas = atlas(scale: material.scale, space: material.space)
    if atlas.isFull { atlas.reset() }
    let assembled = assemble(place, box) { _ in
      let shown = place.scroll.peek(at: time)
      return ScrollBox.Frame(
        position: shown.position, limits: shown.limits, returning: false, events: [],
        gesture: 0, revision: place.scroll.revision)
    }
    atlas.beginFrame()
    for surface in assembled.surfaces where surface.slot.zones.images.isFull {
      surface.slot.zones.images.reset()
    }
    _ = buildStack(
      assembled, baselines: place.scroll.baselines, moment: (time, true),
      target: ((width, height), atlas))
    if let longest = stackLongestLine(
      assembled.surfaces, viewport: assembled.scroll.limits.viewport.x),
      place.scroll.measured(longestLine: longest, version: assembled.material.revision)
    {
      place.notify()
    }
    let pass = Pass(pipelines: pipelines, atlas: atlas, clear: background)
    guard
      let index = encodeStack(
        assembled.surfaces, into: texture, scale: Double(material.scale), pass, commands)
    else { return nil }
    commands.commit()
    commands.waitUntilCompleted()
    buffers[index].busy = false
    return Self.image(texture, space: material.space)
  }
}
