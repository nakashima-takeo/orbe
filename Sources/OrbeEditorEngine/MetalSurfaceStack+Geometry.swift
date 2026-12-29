import AppKit
import OrbeEditorCore
import simd

struct MeasuredKey {
  let sections: Int
  let surfaces: [(version: Int, lineCount: Int)]
}

extension MetalSurfaceStack {
  func bodyHeight(of index: Int) -> Double {
    bodyHeight(sections[index].body)
  }

  private func bodyHeight(_ body: Body) -> Double {
    switch body {
    case .none: 0
    case .picture(let entry): Double(max(0, entry.picture.height))
    case .surface(let surface): height(of: surface)
    case .pair(let left, let right): max(height(of: left), height(of: right))
    case .space(let height): height
    }
  }

  func height(of surface: MetalTextSurface) -> Double {
    guard !surface.isClosed else { return 0 }
    return surface.rows.totalHeight(lineCount: surface.currentLineCount)
  }

  var geometry: StackGeometry {
    if let measured, isMeasured { return measured }
    let previous = measured.take()
    let geometry: StackGeometry
    if let unmeasured, var kept = previous {
      for index in unmeasured.union(indexBySurface.values) {
        let before = kept.setHeight(sectionHeight(of: index), of: index)
        if before != kept.pixels(of: index) {
          committed?.geometry.noteChange(of: index, from: before)
        }
      }
      geometry = kept
    } else {
      if let previous { committed?.geometry.keep(previous) }
      var heights: [Double] = []
      heights.reserveCapacity(sections.count)
      for section in sections { heights.append(section.band + bodyHeight(section.body)) }
      geometry = StackGeometry(heights: heights, scale: Double(scale))
    }
    measured = geometry
    measuredKey = MeasuredKey(sections: sectionsRevision, surfaces: mounted.map(Self.shape(of:)))
    unmeasured = []
    geometryVersion += 1
    return geometry
  }

  private var isMeasured: Bool {
    guard let measuredKey, measuredKey.sections == sectionsRevision,
      measuredKey.surfaces.count == mounted.count
    else { return false }
    let shapes = measuredKey.surfaces
    for index in mounted.indices where Self.shape(of: mounted[index]) != shapes[index] {
      return false
    }
    return true
  }

  private static func shape(of surface: MetalTextSurface) -> (version: Int, lineCount: Int) {
    (surface.isClosed ? -1 : surface.rows.version, surface.currentLineCount)
  }

  private func sectionHeight(of index: Int) -> Double {
    sections[index].band + bodyHeight(of: index)
  }

  func limits() -> LimitsUpdate {
    let geometry = geometry
    let height = Double(size.height)
    var lastTop = geometry.total - height
    if let last = sections.last, let surface = last.anchorSurface, !surface.isClosed {
      lastTop =
        geometry.top(sections.count - 1) + surface.rows.lastTop(lineCount: surface.currentLineCount)
    }
    let cell = mounted.first.map { Double($0.config.cell) } ?? 7
    return LimitsUpdate(
      lastTop: lastTop, lineHeight: Double(style.lineHeight),
      viewport: SIMD2(Double(size.width), height), cell: cell,
      wraps: mounted.allSatisfy { $0.rows.wrapping != nil })
  }

  func top(of surface: MetalTextSurface) -> Double? {
    indexBySurface[ObjectIdentifier(surface)].map { geometry.top($0) }
  }
}

struct CommittedGeometry {
  private(set) var whole: StackGeometry?
  private var changes: [(index: Int, pixels: Int)] = []

  mutating func noteChange(of index: Int, from pixels: Int) {
    guard whole == nil else { return }
    let at = changes.firstIndex { $0.index >= index } ?? changes.endIndex
    guard at == changes.endIndex || changes[at].index != index else { return }
    changes.insert((index, pixels), at: at)
  }

  mutating func keep(_ now: StackGeometry) {
    guard whole == nil else { return }
    var kept = now
    for change in changes { kept.setPixels(change.pixels, of: change.index) }
    whole = kept
    changes = []
  }

  func section(at y: Double, now: StackGeometry) -> Int {
    if let whole { return whole.count(endingAtOrAbove: y) }
    var offset = changes.reduce(0) { $0 + now.pixels(of: $1.index) - $1.pixels }
    var upper = now.count
    for change in changes.reversed() {
      let found = min(upper, now.count(endingAtOrAbove: y, offset: offset))
      if found > change.index { return found }
      upper = change.index
      offset -= now.pixels(of: change.index) - change.pixels
    }
    return min(upper, now.count(endingAtOrAbove: y, offset: offset))
  }

  func top(_ index: Int, now: StackGeometry) -> Double {
    if let whole { return whole.top(index) }
    var below = now.sum(below: index)
    for change in changes where change.index < index {
      below -= now.pixels(of: change.index) - change.pixels
    }
    return Double(below) / now.scale
  }
}
