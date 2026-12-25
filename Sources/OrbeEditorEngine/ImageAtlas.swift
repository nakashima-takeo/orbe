import Metal

final class ImageAtlas {
  struct Entry {
    var page: Int
    var x: Int
    var y: Int
    var width: Int
    var height: Int
  }

  static let pageSize = 1024
  static let maximumPages = 4
  static let maximumSide = pageSize / 2 - ShelfPacker.gap

  private let device: MTLDevice
  private(set) var pages: [MTLTexture] = []
  private var packers: [ShelfPacker] = []
  private var entries: [Int: Entry] = [:]
  private(set) var isFull = false
  private var holdsEarlierFrames = false

  init(device: MTLDevice) {
    self.device = device
  }

  func beginFrame() {
    holdsEarlierFrames = !entries.isEmpty
  }

  func reset() {
    entries.removeAll()
    packers = packers.map { ShelfPacker(size: $0.size) }
    isFull = false
  }

  func entry(_ pixels: ZonePixels) -> Entry? {
    if let entry = entries[pixels.key] { return entry }
    guard !isFull else { return nil }
    guard let entry = place(pixels.width, pixels.height) else {
      isFull = holdsEarlierFrames
      return nil
    }
    pages[entry.page].replace(
      region: MTLRegionMake2D(entry.x, entry.y, pixels.width, pixels.height), mipmapLevel: 0,
      withBytes: pixels.bytes, bytesPerRow: pixels.width * 4)
    entries[pixels.key] = entry
    return entry
  }

  private func place(_ w: Int, _ h: Int) -> Entry? {
    for page in packers.indices {
      if let spot = packers[page].place(w, h) {
        return Entry(page: page, x: spot.x, y: spot.y, width: w, height: h)
      }
    }
    guard pages.count < Self.maximumPages else { return nil }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .rgba8Unorm, width: Self.pageSize, height: Self.pageSize, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    pages.append(texture)
    packers.append(ShelfPacker(size: Self.pageSize))
    guard let spot = packers[packers.count - 1].place(w, h) else { return nil }
    return Entry(page: pages.count - 1, x: spot.x, y: spot.y, width: w, height: h)
  }
}
