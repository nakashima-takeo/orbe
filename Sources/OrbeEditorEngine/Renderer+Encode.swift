import AppKit
import Metal
import OrbeEditorCore
import QuartzCore

struct Pass {
  let pipelines: PipelineGate.Pipelines
  let atlas: GlyphAtlas
  var images: [MTLTexture] = []
  var clear: MTLClearColor?
  var minimapSheet: MTLTexture?
  var minimapLayer: MTLTexture?
  var minimapColors: [UInt32] = []
}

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

  static func setTarget(
    _ encoder: MTLRenderCommandEncoder, size: (width: Int, height: Int),
    origin: SIMD2<Float> = .zero
  ) {
    var target = SIMD4<Float>(Float(size.width), Float(size.height), origin.x, origin.y)
    encoder.setVertexBytes(&target, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
  }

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
    instances.shapes(built.wide.shapes, encoder, pass)
    instances.glyphs(built.wide.images, pass.images, pass.pipelines.color, encoder)
    instances.glyphs(built.wide.text, pass.atlas.monoPages, pass.pipelines.mono, encoder)
    instances.glyphs(built.wide.color, pass.atlas.colorPages, pass.pipelines.color, encoder)
    scissor(built.textScissor)
    instances.shapes(built.characterShapes.under, encoder, pass)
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
    instances.shapes(built.characterShapes.over, encoder, pass)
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
    instances.boxes(built.gutterBoxes, encoder, pass)
    instances.glyphs(built.gutterImages, pass.images, pass.pipelines.color, encoder)
    instances.glyphs(built.markImages, pass.images, pass.pipelines.color, encoder)
    scissor(built.textScissor)
    instances.shapes(built.overlays.over, encoder, pass)
    encoder.setScissorRect(clip)
    instances.shapes(built.shadowShapes, encoder, pass)
    encodeMinimap(built.minimap, instances, encoder, pass, clip)
    encoder.setScissorRect(clip)
    instances.shapes(built.overviewShapes, encoder, pass)
  }

  static func clipped(_ rect: MTLScissorRect, _ clip: MTLScissorRect) -> MTLScissorRect {
    let left = max(rect.x, clip.x)
    let top = max(rect.y, clip.y)
    let right = min(rect.x + rect.width, clip.x + clip.width)
    let bottom = min(rect.y + rect.height, clip.y + clip.height)
    return MTLScissorRect(
      x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
  }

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

  func snapshot(_ id: Int, at time: Double, background: MTLClearColor? = nil) -> CGImage? {
    guard let place = place(id), let pipelines = gate.wait() else { return nil }
    return snapshotStack(place, at: time, pipelines: pipelines, background: background)
  }

  func snapshotTexture(width: Int, height: Int) -> MTLTexture? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    return device.makeTexture(descriptor: descriptor)
  }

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
