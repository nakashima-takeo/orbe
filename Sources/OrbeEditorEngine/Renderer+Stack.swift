import AppKit
import Metal
import OrbeEditorCore
import QuartzCore

/// 面の並びの置き場の 1 コマ。置き場の鍵の中で、置き場の材料を読んで区画の列の変化を引き取り、このコマの位置を読み、面を持つ
/// 区画の面の材料から区画の高さを読み、見えている区画の面の材料を引き取る——1 コマが読む高さと材料の組は、main の 1 回の
/// 出す前か後のどちらかに揃う。面はそれぞれの描く矩形（左右の面は区画の左右）に置いて区画の中身の縦の範囲に切り取り、
/// 絵だけの区画・境の線・見出し（上端に留まっていないもの → 留まっているものと影）・つまみをその上に、同じ符号化に積んで
/// 1 回で出す。
extension Renderer {
  /// 面の並びの置き場の刻み。置き場の材料・スクロールの状態・最後に描いた面の材料・点滅・つまみと面の俯瞰の濃さのどれも
  /// 変わらなければ描かない。文書の形の面の本文か配色がまだ無い間も描かない。
  func tickStack(_ tick: Tick) {
    let place = tick.place
    let clock = tick.clock
    let target = tick.target
    let material = receive(place)
    guard material.visible, material.size.width > 0, material.size.height > 0,
      documentReady(place, material)
    else {
      pause(place, clock)
      return
    }
    let changed = stackChanged(place, at: target)
    let caret = stackCaret(place)
    let caretVisible = caret?.caretVisible(at: target) ?? false
    guard changed || caretVisible != place.drawnCaretVisible else {
      place.recorder.idle(at: CACurrentMediaTime())
      place.idleTicks += 1
      if place.idleTicks >= Self.idleTicksBeforePause {
        pause(place, clock, blinking: caret, after: target, fading: stackFading(place))
      }
      return
    }
    place.idleTicks = 0
    let atlas = atlas(scale: material.scale, space: material.space)
    if atlas.isFull, gpuInflight == 0 { atlas.reset() }
    let pictures = place.pictures(device)
    if pictures.images.isFull, gpuInflight == 0 { pictures.images.reset() }
    guard place.unpresented < tick.frameTarget.limit, gpuInflight < Self.gpuLimit,
      !atlas.isFull, !pictures.images.isFull, let acquired = tick.frameTarget.acquire()
    else {
      place.owed = true
      place.recorder.skipped()
      return
    }
    drawStack(place, into: acquired, at: target, Pass(pipelines: tick.pipelines, atlas: atlas))
    if !changed {
      pause(place, clock, blinking: caret, after: target, fading: stackFading(place))
    }
  }

  /// 文書の形の並びに載っている面の本文と配色が在るか（つまみの並びと、面が載っていない文書の形の並びは true）。
  func documentReady(_ place: PlaceSlot, _ material: PlaceMaterial) -> Bool {
    guard material.overview == .document, case .surface(let id)? = place.sections.first?.body,
      let slot = slot(id)
    else { return true }
    return slot.material.read { $0.content != nil && $0.palette != nil }
  }

  /// 次につまみか面の俯瞰が消え始める時刻（最後に描いた面のうち俯瞰を描く面と、並びのつまみのうち、最も早いもの）。
  func stackFading(_ place: PlaceSlot) -> Double? {
    let surfaces = place.drawnSurfaces.map { id -> Double? in
      guard let slot = slot(id), drawsOverview(slot) else { return nil }
      return slot.motion.wakeAt
    }
    return ([place.motion.wakeAt] + surfaces).compactMap { $0 }.min()
  }

  /// 面 `slot` が俯瞰を描くか——面の俯瞰の濃さの時間の動きは、俯瞰を描く面だけが進める（→ `FrameBuilder.drawOverview`）。
  /// 俯瞰を描かない並びへ移った面の動きは止まったまま残るので、刻みと起きる時刻はこれで面を選んで読む。
  private func drawsOverview(_ slot: SurfaceSlot) -> Bool {
    slot.material.read().arrangement.placing.drawsOverview
  }

  /// 面の並びの描くと決めたコマを組み立てて出す。
  private func drawStack(
    _ place: PlaceSlot, into acquired: AcquiredFrame, at target: Double,
    _ pass: Pass
  ) {
    let began = CACurrentMediaTime()
    var assembled = assemble(place) { material in
      place.scroll.frame(at: target, material: material.revision)
    }
    let revealed = beginStack(place, &assembled, at: target)
    let texture = acquired.texture
    let built = buildStack(
      place, assembled, moment: (target, false),
      target: ((texture.width, texture.height), pass.atlas))
    let widened =
      stackLongestLine(assembled.surfaces, viewport: assembled.scroll.limits.viewport.x).map {
        place.scroll.measured(longestLine: $0, version: assembled.material.revision)
      } ?? false
    guard let commands = queue.makeCommandBuffer(),
      let bufferIndex = encodeStack(place, assembled, into: texture, pass, commands)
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
        atlasDirty: pass.atlas.isFull || place.pictures(device).images.isFull
          || assembled.surfaces.contains { $0.slot.zones.images.isFull },
        moved: widened || revealed,
        fieldRevealed: assembled.surfaces.contains { $0.slot.builder.fieldRevealed }),
      commands, acquired, bufferIndex: bufferIndex)
    for surface in assembled.surfaces { surface.slot.prefetchMinimap(surface.material) }
  }

  /// 点滅の位相を決めるキャレット——最後に描いた面のうち、キャレットを見せている最初の面の、主のキャレット。
  func stackCaret(_ place: PlaceSlot) -> CaretMaterial? {
    place.drawnSurfaces.lazy.compactMap { self.slot($0)?.material.read().primaryCaret }
      .first(where: \.showsCaret)
  }

  /// 時刻 `t` のコマで描くものが変わったか——置き場の材料の版・スクロールの状態・最後に描いた面の材料の版・つまみと面の
  /// 俯瞰の濃さ（俯瞰を描く面だけ）。
  func stackChanged(_ place: PlaceSlot, at t: Double) -> Bool {
    place.box.revision != place.drawnPlace || place.scroll.revision != place.drawnScroll
      || place.advancing || place.atlasDirty || place.motion.due(at: t)
      || place.drawnSurfaces.contains { id in
        guard let slot = slot(id) else { return true }
        return slot.material.revision != slot.drawnMaterial
          || (slot.motion.due(at: t) && drawsOverview(slot))
      }
  }

  /// 面ごとに組版のキャッシュのコマを始め、取引が頼んだ横の「見えるところまで」を並びの横の位置で解く——折り返さない面の
  /// 区間の x が、その面の本文の列の幅に見えるところまで並びの横の位置を寄せ、範囲をその行まで伸ばす（行の幅の範囲の横の量への
  /// 直し方は `stackLongestLine` と同じ）。寄せたら、このコマの位置と範囲を寄せた後のものにして true。
  func beginStack(_ place: PlaceSlot, _ frame: inout StackFrame, at t: Double) -> Bool {
    let viewport = frame.scroll.limits.viewport.x
    var revealed = false
    for surface in frame.surfaces {
      beginLines(surface.slot, surface.material)
      guard let reveal = pendingReveal(surface.slot, surface.material) else { continue }
      let lineWidth = reveal.lineWidth - reveal.textWidth + viewport
      if place.scroll.reveal(reveal.x, lineWidth: lineWidth, area: reveal.textWidth) {
        revealed = true
      }
    }
    guard revealed else { return false }
    let shown = place.scroll.peek(at: t)
    frame.scroll.position.x = shown.position.x
    frame.scroll.limits = shown.limits
    frame.scroll.revision = place.scroll.revision
    frame.thumbs = Self.thumbs(frame)
    return true
  }

  /// 面ごとにコマを組み（組版のキャッシュのコマは `beginStack` が始めてある。面の中の縦の位置は、並びの位置から区画の上端を
  /// 引いたもの。折り返す面は横に送らない。描く先の大きさは面の大きさ。俯瞰を描く面には、範囲を面の本文の区画の言葉に
  /// 直して渡す）、並びが面の上に描くものを組む。`moment` はコマの時刻と、
  /// キャレットを点滅の位相に依らず描くか（撮影）、`target` は描く先の大きさ（px）とアトラス。
  func buildStack(
    _ place: PlaceSlot, _ frame: StackFrame, moment: (time: Double, steady: Bool),
    target: (pixels: (width: Int, height: Int), atlas: GlyphAtlas)
  ) -> [(StackedSurface, caretVisible: Bool)] {
    target.atlas.beginFrame()
    let pictures = place.pictures(device)
    pictures.images.beginFrame()
    let built = frame.surfaces.map { surface in
      let material = surface.material
      if surface.slot.zones.images.isFull, gpuInflight == 0 { surface.slot.zones.images.reset() }
      surface.slot.zones.images.beginFrame()
      let caret = material.primaryCaret
      let caretVisible = moment.steady ? caret.showsCaret : caret.caretVisible(at: moment.time)
      let x = material.rows.wrapping == nil ? frame.scroll.position.x : 0
      let limits =
        material.arrangement.placing.drawsOverview
        ? Self.overviewLimits(frame.scroll.limits, surface.slot, material) : frame.scroll.limits
      surface.slot.build(
        material,
        scroll: FrameScroll(
          position: SIMD2(x, frame.scroll.position.y - surface.top), limits: limits,
          baselines: place.scroll.baselines, reduceMotion: frame.material.reduceMotion),
        moment: (caretVisible, moment.time),
        target: (Self.pixelSize(size: material.size, scale: material.scale), target.atlas),
        fonts: fonts)
      return (surface, caretVisible)
    }
    place.decor.decorate(
      frame, motion: place.motion, at: moment.time,
      StackDecor.Target(
        width: Double(target.pixels.width), height: Double(target.pixels.height),
        scale: Double(frame.material.scale), atlas: target.atlas, fonts: fonts,
        resources: pictures))
    return built
  }

  /// 俯瞰を描く面へ渡す範囲——並びの範囲 `limits` の見えている大きさを、面の本文の区画（本文の幅 × 高さから上端の余白を
  /// 除いた高さ）にし、最も長い行の幅を、横の範囲の端が変わらない幅に直したもの。
  static func overviewLimits(
    _ limits: ScrollPhysics.Limits, _ slot: SurfaceSlot, _ material: FrameMaterial
  ) -> ScrollPhysics.Limits {
    let layout = slot.config.layout(
      size: material.size, lineCount: material.content?.text.lineCount ?? 1, rows: material.rows,
      arrangement: material.arrangement)
    var converted = limits
    converted.viewport = SIMD2(
      Double(layout.text.width),
      Double(max(0, material.size.height - material.arrangement.placing.inset)))
    converted.longestLine = limits.longestLine - limits.viewport.x + converted.viewport.x
    return converted
  }

  /// 並びの横の範囲に測った幅。折り返さない面ごとに、組んだ最も長い行の幅から、その面の本文の列の幅を引く。その最大に、
  /// 並びの見えている幅を足す——範囲の横の端で、どの面の最も長い行も右端まで見える。折り返さない面を描いていなければ nil。
  func stackLongestLine(_ surfaces: [StackedSurface], viewport: Double) -> Double? {
    surfaces.lazy.filter { $0.material.rows.wrapping == nil }
      .map { Double($0.slot.builder.longestLine) - Double($0.slot.builder.textWidth) + viewport }
      .max()
  }

  /// 面ごとに組んだコマを、それぞれの描く矩形に置いて区画の中身の縦の範囲に切り取り、並びが面の上に描くものと 1 つの
  /// 符号化に積む（面のミニマップの装飾は、その前に画面外の 1 枚へ描く）。
  func encodeStack(
    _ place: PlaceSlot, _ frame: StackFrame, into texture: MTLTexture, _ pass: Pass,
    _ commands: MTLCommandBuffer
  ) -> Int? {
    let decor = place.decor
    let scale = Double(frame.material.scale)
    let length = frame.surfaces.reduce(decor.byteCount) { $0 + $1.slot.builder.byteCount }
    guard let index = acquireBuffer(length: length) else { return nil }
    buffers[index].busy = true
    let instances = InstanceWriter(buffer: buffers[index].buffer)
    let passes = frame.surfaces.map { framePass($0.slot, $0.material, pass) }
    for (surface, surfacePass) in zip(frame.surfaces, passes) {
      guard encodeMinimapLayer(surface.slot.builder, instances, surfacePass, commands) else {
        return index
      }
    }
    guard let encoder = beginPass(into: texture, pass, commands) else { return index }
    let size = (texture.width, texture.height)
    for (surface, surfacePass) in zip(frame.surfaces, passes) {
      let x = Int((surface.x * scale).rounded())
      let width = Self.pixelSize(size: surface.material.size, scale: surface.material.scale).width
      let top = Int((surface.clip.lowerBound * scale).rounded())
      let bottom = Int((surface.clip.upperBound * scale).rounded())
      Self.setTarget(encoder, size: size, origin: SIMD2(Float(x), 0))
      encodeLayers(
        surface.slot.builder, instances, encoder, surfacePass,
        clip: Self.clipped(
          MTLScissorRect(x: x, y: top, width: width, height: max(0, bottom - top)),
          MTLScissorRect(x: 0, y: 0, width: texture.width, height: texture.height)),
        origin: (x, 0))
    }
    Self.setTarget(encoder, size: size)
    let pictures = place.pictures(device).images.pages
    for piece in decor.pieces {
      encoder.setScissorRect(piece.clip)
      instances.boxes(piece.layers.boxes, encoder, pass)
      instances.shapes(piece.layers.shapes, encoder, pass)
      instances.glyphs(piece.layers.images, pictures, pass.pipelines.color, encoder)
      instances.glyphs(piece.layers.text, pass.atlas.monoPages, pass.pipelines.mono, encoder)
      instances.glyphs(piece.layers.color, pass.atlas.colorPages, pass.pipelines.color, encoder)
    }
    encoder.endEncoding()
    return index
  }

  /// 面の並びの置き場の時刻 `time` のコマを画面外に描いた絵（→ `snapshot`）。
  func snapshotStack(
    _ place: PlaceSlot, at time: Double, pipelines: PipelineGate.Pipelines,
    background: MTLClearColor?
  ) -> CGImage? {
    let material = receive(place)
    let (width, height) = Self.pixelSize(size: material.size, scale: material.scale)
    guard width > 0, height > 0, documentReady(place, material),
      let texture = snapshotTexture(width: width, height: height),
      let commands = queue.makeCommandBuffer()
    else { return nil }
    let atlas = atlas(scale: material.scale, space: material.space)
    if atlas.isFull { atlas.reset() }
    let pictures = place.pictures(device)
    if pictures.images.isFull { pictures.images.reset() }
    var assembled = assemble(place) { _ in
      let shown = place.scroll.peek(at: time)
      return ScrollBox.Frame(
        position: shown.position, limits: shown.limits, advancing: false, events: [],
        gesture: 0, revision: place.scroll.revision)
    }
    let revealed = beginStack(place, &assembled, at: time)
    _ = buildStack(
      place, assembled, moment: (time, true), target: ((width, height), atlas))
    let widened =
      stackLongestLine(assembled.surfaces, viewport: assembled.scroll.limits.viewport.x).map {
        place.scroll.measured(longestLine: $0, version: assembled.material.revision)
      } ?? false
    if widened || revealed || assembled.surfaces.contains(where: { $0.slot.builder.fieldRevealed })
    {
      place.notify()
    }
    let pass = Pass(pipelines: pipelines, atlas: atlas, clear: background)
    guard let index = encodeStack(place, assembled, into: texture, pass, commands) else {
      return nil
    }
    commands.commit()
    commands.waitUntilCompleted()
    buffers[index].busy = false
    return Self.image(texture, space: material.space)
  }
}
