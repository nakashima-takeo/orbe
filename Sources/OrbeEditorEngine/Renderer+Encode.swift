import AppKit
import Metal
import OrbeEditorCore
import QuartzCore

/// 符号化の決まりごと（パイプライン・アトラスの頁・消す色・ミニマップの字形の表と装飾の 1 枚と色の表）。
struct Pass {
  let pipelines: PipelineGate.Pipelines
  let atlas: GlyphAtlas
  /// 絵の差し込みの画像の地図の頁。
  var images: [MTLTexture] = []
  /// 消す色。nil は透明（下の地を透かす）。
  var clear: MTLClearColor?
  var minimapSheet: MTLTexture?
  var minimapLayer: MTLTexture?
  /// ミニマップの字の色（0 は素の文字色、1… は役割）。
  var minimapColors: [UInt32] = []
}

/// 命令の列 1 つの instance の buffer に、描く層の順に詰めていく（層ごとに 256 バイトに揃える）。
final class InstanceWriter {
  let buffer: MTLBuffer
  private var offset = 0

  init(buffer: MTLBuffer) {
    self.buffer = buffer
  }

  func upload<T>(_ items: [T]) -> Int? {
    guard !items.isEmpty else { return nil }
    let start = offset
    precondition(
      start + items.count * MemoryLayout<T>.stride <= buffer.length,
      "instance の buffer が足りない（byteCount と描く層の並びが食い違っている）")
    items.withUnsafeBytes {
      buffer.contents().advanced(by: start).copyMemory(from: $0.baseAddress!, byteCount: $0.count)
    }
    offset += (items.count * MemoryLayout<T>.stride + 255) & ~255
    return start
  }

  func glyphs(
    _ pages: [[GlyphInstance]], _ textures: [MTLTexture], _ pipeline: MTLRenderPipelineState,
    _ encoder: MTLRenderCommandEncoder
  ) {
    for (page, items) in pages.enumerated() where page < textures.count {
      guard let start = upload(items) else { continue }
      encoder.setRenderPipelineState(pipeline)
      encoder.setVertexBuffer(buffer, offset: start, index: 0)
      encoder.setFragmentTexture(textures[page], index: 0)
      encoder.drawPrimitives(
        type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: items.count)
    }
  }

  func boxes(_ items: [BoxInstance], _ encoder: MTLRenderCommandEncoder, _ pass: Pass) {
    guard let start = upload(items) else { return }
    encoder.setRenderPipelineState(pass.pipelines.box)
    encoder.setVertexBuffer(buffer, offset: start, index: 0)
    encoder.drawPrimitives(
      type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: items.count)
  }

  func shapes(_ items: [ShapeInstance], _ encoder: MTLRenderCommandEncoder, _ pass: Pass) {
    guard let start = upload(items) else { return }
    encoder.setRenderPipelineState(pass.pipelines.shape)
    encoder.setVertexBuffer(buffer, offset: start, index: 0)
    encoder.drawPrimitives(
      type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: items.count)
  }
}

extension Renderer {
  /// 組み立てた instance を GPU の buffer に写し、描く命令を積む。buffer が全部使用中なら nil（待たない）。
  func encode(
    _ built: FrameBuilder, into texture: MTLTexture, _ pass: Pass, _ commands: MTLCommandBuffer
  ) -> Int? {
    guard let index = acquireBuffer(length: built.byteCount) else { return nil }
    buffers[index].busy = true
    encode(built, buffer: buffers[index].buffer, into: texture, pass, commands)
    return index
  }

  func acquireBuffer(length: Int) -> Int? {
    let needed = max(length, 64 << 10)
    if let index = buffers.firstIndex(where: { !$0.busy && $0.buffer.length >= needed }) {
      return index
    }
    if let index = buffers.firstIndex(where: { !$0.busy }) {
      guard let buffer = device.makeBuffer(length: needed * 2, options: .storageModeShared) else {
        return nil
      }
      buffers[index].buffer = buffer
      return index
    }
    guard buffers.count < Self.gpuLimit,
      let buffer = device.makeBuffer(length: needed * 2, options: .storageModeShared)
    else { return nil }
    buffers.append((buffer, false))
    return buffers.count - 1
  }

  /// 1 コマの重ねる順（ここが唯一の置き場）。下から、上端の余白の下に切り取って 行の型の地 → 面の幅の層（畳みの帯）の
  /// 箱 → 画像 → 字 → 色付きの字、本文の列に切り取って 選択の
  /// 地・未確定の文字の地 → 強調の地 → 行の装備（空白の丸点・URL の下線）、行番号の列と本文の列に切り取って
  /// 絵の差し込みの箱（影 → 塗り → 枠線。影は行番号の列にも落ち、行番号と印がその上に出る）、本文の列に切り取って
  /// 絵の差し込みの画像 → 絵の差し込みの文の選択の地 → 本文の字と長い行の「ほか N 字」と絵の差し込みの字 → 色付きの
  /// 字（絵文字など）、絵の差し込みの入力欄ごとにその矩形と本文の列の交わりに切り取って 入力欄の選択と未確定の
  /// 地 → 字 → 色付きの字 → 下線とキャレット、行番号の列に切り取って 行番号 → git の印と行の頭の線 → 行の頭の印の絵、
  /// 本文の列に切り取って 未確定の文字の下線・キャレット・落とす位置の印、面の全体で 影（上端・ミニマップの左）→
  /// ミニマップ（字 → 装飾）→ 俯瞰の図形（縦スクロールバーの印 → 縁 → ミニマップの帯・縦横のつまみ）。地は描かない
  /// （透明に消し、下の地を透かす）。ミニマップの装飾は先に画面外の 1 枚に描き、組として不透明度 .9 で重ねる（重なる
  /// 装飾が組として 1 回だけ透ける）。
  func encode(
    _ built: FrameBuilder, buffer: MTLBuffer, into texture: MTLTexture, _ pass: Pass,
    _ commands: MTLCommandBuffer
  ) {
    let instances = InstanceWriter(buffer: buffer)
    guard encodeMinimapLayer(built, instances, pass, commands),
      let encoder = beginPass(into: texture, pass, commands)
    else { return }
    encodeLayers(
      built, instances, encoder, pass,
      clip: MTLScissorRect(x: 0, y: 0, width: texture.width, height: texture.height))
    encoder.endEncoding()
  }

  /// ミニマップの装飾を、画面外の 1 枚に描く命令を積む（装飾が無ければ何もしない）。積めなければ false。
  func encodeMinimapLayer(
    _ built: FrameBuilder, _ instances: InstanceWriter, _ pass: Pass, _ commands: MTLCommandBuffer
  ) -> Bool {
    guard let layer = pass.minimapLayer, !built.minimap.decorations.isEmpty else { return true }
    let descriptor = MTLRenderPassDescriptor()
    descriptor.colorAttachments[0].texture = layer
    descriptor.colorAttachments[0].loadAction = .clear
    descriptor.colorAttachments[0].storeAction = .store
    descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else {
      return false
    }
    Self.setTarget(encoder, size: (layer.width, layer.height))
    instances.shapes(built.minimap.decorations, encoder, pass)
    encoder.endEncoding()
    return true
  }

  /// 描く先 `texture` を消す色で消して、描く命令を積み始める。
  func beginPass(into texture: MTLTexture, _ pass: Pass, _ commands: MTLCommandBuffer)
    -> MTLRenderCommandEncoder?
  {
    let descriptor = MTLRenderPassDescriptor()
    descriptor.colorAttachments[0].texture = texture
    descriptor.colorAttachments[0].loadAction = .clear
    descriptor.colorAttachments[0].storeAction = .store
    descriptor.colorAttachments[0].clearColor =
      pass.clear ?? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: descriptor) else {
      return nil
    }
    Self.setTarget(encoder, size: (texture.width, texture.height))
    return encoder
  }

  /// 頂点の段に、描く先の大きさ（px）と、図形と字の座標に足す左上 `origin`（px）を渡す（シェーダの `Target`）。
  static func setTarget(
    _ encoder: MTLRenderCommandEncoder, size: (width: Int, height: Int),
    origin: SIMD2<Float> = .zero
  ) {
    var target = SIMD4<Float>(Float(size.width), Float(size.height), origin.x, origin.y)
    encoder.setVertexBytes(&target, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
  }

  /// 組んだ面 1 枚の層を重ねる順に積む。面は描く先の左上 `origin`（px）から描き（切り取りに足す。組んだ座標に足すのは頂点の
  /// 段で、呼び手が `setTarget` で同じ左上を置いておく）、切り取りはどれも `clip`（描く先の px）の中に収める。
  func encodeLayers(
    _ built: FrameBuilder, _ instances: InstanceWriter, _ encoder: MTLRenderCommandEncoder,
    _ pass: Pass, clip: MTLScissorRect, origin: (x: Int, y: Int) = (0, 0)
  ) {
    let scissor = { (rect: MTLScissorRect) in
      var moved = rect
      moved.x += origin.x
      moved.y += origin.y
      encoder.setScissorRect(Self.clipped(moved, clip))
    }
    scissor(built.lineScissor)
    instances.shapes(built.lineBackgrounds, encoder, pass)
    instances.boxes(built.wide.boxes, encoder, pass)
    instances.glyphs(built.wide.images, pass.images, pass.pipelines.color, encoder)
    instances.glyphs(built.wide.text, pass.atlas.monoPages, pass.pipelines.mono, encoder)
    instances.glyphs(built.wide.color, pass.atlas.colorPages, pass.pipelines.color, encoder)
    scissor(built.textScissor)
    instances.shapes(built.overlays.under, encoder, pass)
    instances.shapes(built.highlightShapes, encoder, pass)
    instances.shapes(built.decorShapes, encoder, pass)
    scissor(built.zoneScissor)
    instances.boxes(built.zoneBoxes, encoder, pass)
    scissor(built.textScissor)
    instances.glyphs(built.zoneImages, pass.images, pass.pipelines.color, encoder)
    instances.shapes(built.zoneSelectionShapes, encoder, pass)
    instances.glyphs(built.text, pass.atlas.monoPages, pass.pipelines.mono, encoder)
    instances.glyphs(built.color, pass.atlas.colorPages, pass.pipelines.color, encoder)
    for field in built.fieldLayers {
      scissor(field.scissor)
      instances.shapes(field.overlays.under, encoder, pass)
      instances.glyphs(field.text, pass.atlas.monoPages, pass.pipelines.mono, encoder)
      instances.glyphs(field.color, pass.atlas.colorPages, pass.pipelines.color, encoder)
      instances.shapes(field.overlays.over, encoder, pass)
    }
    scissor(built.gutterScissor)
    instances.glyphs(built.gutter, pass.atlas.monoPages, pass.pipelines.mono, encoder)
    instances.shapes(built.shapes, encoder, pass)
    instances.glyphs(built.markImages, pass.images, pass.pipelines.color, encoder)
    scissor(built.textScissor)
    instances.shapes(built.overlays.over, encoder, pass)
    encoder.setScissorRect(clip)
    instances.shapes(built.shadowShapes, encoder, pass)
    encodeMinimap(built.minimap, instances, encoder, pass, clip)
    encoder.setScissorRect(clip)
    instances.shapes(built.overviewShapes, encoder, pass)
  }

  /// 切り取り `rect` を `clip` との交わりにする。
  static func clipped(_ rect: MTLScissorRect, _ clip: MTLScissorRect) -> MTLScissorRect {
    let left = max(rect.x, clip.x)
    let top = max(rect.y, clip.y)
    let right = min(rect.x + rect.width, clip.x + clip.width)
    let bottom = min(rect.y + rect.height, clip.y + clip.height)
    return MTLScissorRect(
      x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
  }

  /// ミニマップの字（チャンクごとに上端を入れて描く）と、装飾の 1 枚。
  private func encodeMinimap(
    _ minimap: MinimapFrame, _ instances: InstanceWriter, _ encoder: MTLRenderCommandEncoder,
    _ pass: Pass, _ clip: MTLScissorRect
  ) {
    let rect = minimap.rect
    guard rect.z > 0, rect.w > 0 else { return }
    let left = Int(min(max(0, rect.x), Float(clip.width)))
    let right = Int(min(max(Float(left), rect.x + rect.z), Float(clip.width)))
    encoder.setScissorRect(
      Self.clipped(MTLScissorRect(x: left, y: 0, width: right - left, height: clip.height), clip))
    if let sheet = pass.minimapSheet, !minimap.chunks.isEmpty {
      encoder.setRenderPipelineState(pass.pipelines.minimap)
      encoder.setFragmentTexture(sheet, index: 0)
      var colors = pass.minimapColors
      encoder.setFragmentBytes(
        &colors, length: MemoryLayout<UInt32>.stride * colors.count, index: 1)
      for chunk in minimap.chunks {
        guard let start = instances.upload(chunk.cells) else { continue }
        var uniforms = minimap.uniforms
        uniforms.origin.y = chunk.top
        encoder.setVertexBuffer(instances.buffer, offset: start, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<MinimapUniforms>.stride, index: 2)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MinimapUniforms>.stride, index: 0)
        encoder.drawPrimitives(
          type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: chunk.cells.count)
      }
    }
    if let layer = pass.minimapLayer, !minimap.decorations.isEmpty {
      let quad = GlyphInstance(
        position: SIMD2(rect.x, rect.y), size: SIMD2(Float(layer.width), Float(layer.height)),
        uv: SIMD2(0, 0), color: 0xFFFF_FFFF)
      var opacity = Float(MinimapCharSheet.opacity)
      encoder.setFragmentBytes(&opacity, length: MemoryLayout<Float>.size, index: 0)
      instances.glyphs([[quad]], [layer], pass.pipelines.layer, encoder)
    }
  }

  /// 組んだコマを描く決まりごとを足す——絵の差し込みの画像の地図の頁と、ミニマップの字形の表
  /// （倍率ごとに 1 回作る）・装飾の 1 枚（ミニマップの大きさ。変われば作り直す）・字の色の表。
  func framePass(_ slot: SurfaceSlot, _ material: FrameMaterial, _ pass: Pass) -> Pass {
    var pass = pass
    pass.images = slot.zones.images.pages
    let minimap = slot.builder.minimap
    guard !minimap.chunks.isEmpty || !minimap.decorations.isEmpty, let palette = material.palette
    else { return pass }
    if slot.minimapSheet?.scale != minimap.scale {
      slot.minimapSheet = makeSheet(scale: minimap.scale, font: slot.config.font).map {
        (minimap.scale, $0)
      }
    }
    pass.minimapSheet = slot.minimapSheet?.texture
    let width = Int(minimap.rect.z)
    let height = Int(minimap.rect.w)
    if !minimap.decorations.isEmpty {
      if slot.minimapLayer?.width != width || slot.minimapLayer?.height != height {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        slot.minimapLayer = device.makeTexture(descriptor: descriptor)
      }
      pass.minimapLayer = slot.minimapLayer
    }
    pass.minimapColors =
      [palette.text.color.packed]
      + palette.roles.map(\.color.packed)
    return pass
  }

  /// 字形の表を 1 枚の texture に並べる（字形 `g` の (x, y) は texel (g × 幅 + x, y)）。
  private func makeSheet(scale: Int, font: CTFont) -> MTLTexture? {
    let sheet = MinimapCharSheet(scale: scale, font: font)
    let width = MinimapLine.glyphCount * sheet.glyphWidth
    let height = sheet.glyphHeight
    var bytes = [UInt8](repeating: 0, count: width * height)
    for glyph in 0..<MinimapLine.glyphCount {
      for y in 0..<height {
        for x in 0..<sheet.glyphWidth {
          bytes[y * width + glyph * sheet.glyphWidth + x] = sheet.value(glyph, x: x, y: y)
        }
      }
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .shaderRead
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    texture.replace(
      region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes,
      bytesPerRow: width)
    return texture
  }

  // MARK: - 撮影

  /// 置き場 `id` の時刻 `time` のコマを画面外に描いた絵（面が描く色空間の絵）。スクロールの位置と、ミニマップの見えている範囲の枠・
  /// スクロールバーのつまみの濃さは、この時刻で決まる。キャレットは点滅の位相に依らず、焦点があれば描く。`background` を
  /// 与えればその不透明な地に描く（無ければ透明な地）。シェーダのコンパイルが済むまで待つ。
  func snapshot(_ id: Int, at time: Double, background: MTLClearColor? = nil) -> CGImage? {
    guard let place = place(id), let pipelines = gate.wait() else { return nil }
    if let box = place.stack {
      return snapshotStack(place, box, at: time, pipelines: pipelines, background: background)
    }
    guard let slot = place.surface else { return nil }
    let material = place.take(slot)
    let (width, height) = Self.pixelSize(material)
    guard material.content != nil, material.palette != nil, width > 0, height > 0,
      let texture = snapshotTexture(width: width, height: height),
      let commands = queue.makeCommandBuffer()
    else { return nil }
    let atlas = atlas(scale: material.scale, space: material.space)
    if atlas.isFull { atlas.reset() }
    if slot.zones.images.isFull { slot.zones.images.reset() }
    let revealed = begin(slot, material, scroll: place.scroll)
    atlas.beginFrame()
    slot.zones.images.beginFrame()
    let built = slot.builder
    let shown = place.scroll.peek(at: time)
    slot.build(
      material,
      scroll: FrameScroll(
        position: shown.position, limits: shown.limits, baselines: place.scroll.baselines),
      moment: (material.primaryCaret.showsCaret, time),
      target: ((width, height), atlas),
      fonts: fonts)
    let widened = place.scroll.measured(
      longestLine: built.longestLine, version: material.content?.version)
    if widened || revealed || built.fieldRevealed { place.notify() }
    guard
      let buffer = device.makeBuffer(
        length: max(built.byteCount, 256), options: .storageModeShared)
    else { return nil }
    encode(
      built, buffer: buffer, into: texture,
      framePass(slot, material, Pass(pipelines: pipelines, atlas: atlas, clear: background)),
      commands)
    commands.commit()
    commands.waitUntilCompleted()
    return Self.image(texture, space: material.space)
  }

  /// 撮影の描く先（画面外・CPU から読める）。
  func snapshotTexture(width: Int, height: Int) -> MTLTexture? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    return device.makeTexture(descriptor: descriptor)
  }

  /// 描き終えた撮影の描く先を、色空間 `space` の絵にする。
  static func image(_ texture: MTLTexture, space: CGColorSpace) -> CGImage? {
    let (width, height) = (texture.width, texture.height)
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    texture.getBytes(
      &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
      space: space,
      bitmapInfo: CGBitmapInfo(
        rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }
}
