import AppKit
import OrbeEditorCore
import os

struct PlaceMaterial: @unchecked Sendable {
  var revision = 0
  var replacedSections: [PlaceSection]?
  var placedSections: [Int: PlaceSection] = [:]
  var split: (left: Double, right: Double) = (0, 0)
  var dividerStyle = StackLayout.Divider.Style.line
  var dividerHighlighted = false
  var size = CGSize.zero
  var scale: CGFloat = 2
  var space = FrameMaterial.defaultSpace
  var visible = false
  var pictures: [Int: ZoneMaterial] = [:]
  var headers: [Int: ZoneMaterial] = [:]
  var textSelection: StackTextSelection?
  var palette: StackPalette?
  var thumb = OverviewInput()
  var reduceMotion = false
  var overview = StackOverview.thumbs

  mutating func place(_ change: PlaceSectionsChange) {
    switch change {
    case .whole(let list):
      replacedSections = list
      placedSections = [:]
    case .changed(let changed):
      for (index, section) in changed { placedSections[index] = section }
    }
  }
}

enum PlaceSectionsChange {
  case whole([PlaceSection])
  case changed([(index: Int, section: PlaceSection)])
}

struct PlaceSection: Sendable {
  enum Body: Sendable {
    case none
    case picture(Double)
    case surface(Int)
    case pair(Int, Int)
    case space(Double)
  }

  var band: Double
  var header: StackHeaderShadow?
  var body: Body

  func height(surface: (Int) -> Double) -> Double {
    let body =
      switch body {
      case .none: 0.0
      case .picture(let height), .space(let height): height
      case .surface(let id): surface(id)
      case .pair(let left, let right): max(surface(left), surface(right))
      }
    return band + body
  }

  var holdsSurface: Bool {
    switch body {
    case .surface, .pair: true
    case .none, .picture, .space: false
    }
  }
}

struct StackPalette: Sendable {
  var thumb: FrameColor
  var thumbHover: FrameColor
  var thumbActive: FrameColor
  var thumbThickness: (vertical: CGFloat, horizontal: CGFloat)
  var motion: SurfaceConfig.Overview
  var shadow: FrameColor
  var divider: FrameColor
  var highlight: (color: FrameColor, width: Double)?
  var selection: FrameColor
  var inactiveSelection: FrameColor

  @MainActor
  init(
    style: TextSurfaceStyle, divider: StackLayout.Divider, _ appearance: NSAppearance,
    _ space: CGColorSpace
  ) {
    let resolve = { (color: NSColor) in FrameColor(color, appearance: appearance, space: space) }
    thumb = resolve(style.overview.scrollbar.slider)
    thumbHover = resolve(style.overview.scrollbar.sliderHover)
    thumbActive = resolve(style.overview.scrollbar.sliderActive)
    thumbThickness = (style.overview.scrollbar.width, style.overview.scrollbar.horizontalHeight)
    motion = SurfaceConfig.Overview(style.overview)
    shadow = resolve(style.overview.topShadow)
    self.divider = resolve(divider.color)
    highlight = divider.highlight.map { (resolve($0.color), Double($0.width)) }
    selection = resolve(style.selectionColor)
    inactiveSelection = resolve(style.inactiveSelectionColor)
  }
}

final class PlaceBox: Sendable {
  private let state = OSAllocatedUnfairLock(initialState: PlaceMaterial())

  var revision: Int { state.withLock { $0.revision } }

  @discardableResult
  func update(_ body: (inout PlaceMaterial) -> Void) -> Int {
    state.withLockUnchecked { material in
      body(&material)
      material.revision += 1
      return material.revision
    }
  }

  func read<T>(_ body: (PlaceMaterial) -> T) -> T {
    state.withLockUnchecked { body($0) }
  }

  func take<T>(_ body: (inout PlaceMaterial) -> T) -> T {
    state.withLockUnchecked { body(&$0) }
  }
}

struct StackGeometry {
  let scale: Double
  private var pixels: [Int]
  private var tree: [Int]

  init(heights: some Sequence<Double>, scale: Double) {
    self.scale = scale
    pixels = heights.map { Self.pixels($0, scale) }
    tree = [0] + pixels
    for index in tree.indices.dropFirst() {
      let parent = index + (index & -index)
      if parent < tree.count { tree[parent] += tree[index] }
    }
  }

  private static func pixels(_ height: Double, _ scale: Double) -> Int {
    Int((max(0, height) * scale).rounded())
  }

  var count: Int { pixels.count }

  func top(_ index: Int) -> Double { Double(sum(below: index)) / scale }

  var total: Double { top(count) }

  func height(of index: Int) -> Double { Double(pixels[index]) / scale }

  func pixels(of index: Int) -> Int { pixels[index] }

  @discardableResult
  mutating func setHeight(_ height: Double, of index: Int) -> Int {
    let before = pixels[index]
    setPixels(Self.pixels(height, scale), of: index)
    return before
  }

  mutating func setPixels(_ count: Int, of index: Int) {
    let delta = count - pixels[index]
    guard delta != 0 else { return }
    pixels[index] = count
    var node = index + 1
    while node < tree.count {
      tree[node] += delta
      node += node & -node
    }
  }

  func sum(below index: Int) -> Int {
    var sum = 0
    var node = index
    while node > 0 {
      sum += tree[node]
      node -= node & -node
    }
    return sum
  }

  func sections(from: Double, to: Double) -> Range<Int> {
    let low = count(endingAtOrAbove: from)
    var below = sum(below: low)
    var end = low
    while end < count, Double(below) / scale < to {
      below += pixels[end]
      end += 1
    }
    return low..<end
  }

  func count(endingAtOrAbove y: Double, offset: Int = 0) -> Int {
    var low = 0
    var below = -offset
    var step = count == 0 ? 0 : 1 << (Int.bitWidth - 1 - count.leadingZeroBitCount)
    while step > 0 {
      let node = low + step
      if node <= count, Double(below + tree[node]) / scale <= y {
        low = node
        below += tree[node]
      }
      step >>= 1
    }
    return low
  }
}

struct StackPlacement: Equatable {
  let top: Double
  let bottom: Double
  let headerTop: Double
  let stuck: Bool
  let bodyTop: Double

  func hitsHeader(_ y: Double, header: Double) -> Bool {
    y >= headerTop && y < headerTop + header
  }
}

extension StackGeometry {
  func placement(of index: Int, header: Double, position: Double) -> StackPlacement {
    let top = self.top(index) - position
    let bottom = index == count - 1 ? Double.infinity : self.top(index + 1) - position
    let headerTop = min(max(top, 0), bottom - header)
    return StackPlacement(
      top: top, bottom: bottom, headerTop: headerTop, stuck: headerTop > top,
      bodyTop: max(0, top + header, headerTop + header))
  }
}
