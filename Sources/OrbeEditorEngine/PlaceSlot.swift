import AppKit
import Metal
import simd

final class PlaceSlot {
  let id: Int
  let scroll: ScrollBox
  let notify: @Sendable () -> Void
  var target: FrameTarget?
  var clock: FrameClock?
  let recorder = FrameRecorder()
  let box: PlaceBox
  var drawnPlace = -1
  var drawnSurfaces: [Int] = []
  var unpresented = 0
  var owed = false
  var idleTicks = 0
  var drawnScroll = -1
  var drawnPosition: SIMD2<Double>?
  var advancing = false
  var drawnCaretVisible = false
  var atlasDirty = false
  var keystrokes: [Double] = []
  var blinkTimer: CFRunLoopTimer?
  let decor = StackDecor()
  let motion = OverviewMotion()
  private var pictureResources: ZoneResources?
  private(set) var sections: [PlaceSection] = []
  private(set) var surfaceIndices: Set<Int> = []
  var geometry: StackGeometry?

  init(id: Int, scroll: ScrollBox, box: PlaceBox, notify: @escaping @Sendable () -> Void) {
    self.id = id
    self.scroll = scroll
    self.box = box
    self.notify = notify
  }

  func receive(_ material: inout PlaceMaterial) {
    if let replaced = material.replacedSections.take() {
      sections = replaced
      surfaceIndices = Set(replaced.indices.filter { replaced[$0].holdsSurface })
      geometry = nil
    }
    for (index, section) in material.placedSections {
      sections[index] = section
      if section.holdsSurface {
        surfaceIndices.insert(index)
      } else {
        surfaceIndices.remove(index)
        geometry?.setHeight(section.height { _ in 0 }, of: index)
      }
    }
    material.placedSections.removeAll()
  }

  func pictures(_ device: MTLDevice) -> ZoneResources {
    if let pictureResources { return pictureResources }
    let resources = ZoneResources(device: device)
    pictureResources = resources
    return resources
  }
}
