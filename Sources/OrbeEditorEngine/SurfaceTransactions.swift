import AppKit
import OrbeEditorCore

@MainActor
enum SurfaceTransactions {
  private static var depth = 0
  private static var running = 0
  private static var held: [HeldSurface] = []
  private static var followUps: [() -> Void] = []
  private static var committing = 0

  static func perform(_ body: () -> Void, then: (() -> Void)?) {
    depth += 1
    body()
    depth -= 1
    if let then { followUps.append(then) }
    settle()
  }

  static func began() { running += 1 }

  static func finished(_ surface: MetalTextSurface) {
    running -= 1
    guard !surface.isClosed else {
      surface.discardTransaction()
      return settle()
    }
    if depth == 0, nothingHeld, surface.partner == nil, commitAlone(surface) {
      return runFollowUps()
    }
    surface.transaction?.held = true
    held.append(HeldSurface(surface: surface))
    settle()
  }

  static func forget(_ surface: MetalTextSurface) {
    guard surface.transaction?.held == true else { return }
    held.removeAll { $0.surface == nil || $0.surface === surface }
    surface.discardTransaction()
  }

  private static func settle() {
    guard depth == 0 else { return }
    let ready = takeReady()
    if !ready.isEmpty { commit(ready) }
    runFollowUps()
  }

  private static func runFollowUps() {
    guard running == 0, nothingHeld, committing == 0 else { return }
    while !followUps.isEmpty { followUps.removeFirst()() }
  }

  private static func commitAlone(_ surface: MetalTextSurface) -> Bool {
    committing += 1
    defer { committing -= 1 }
    depth += 1
    surface.settleFoldEntry()
    surface.settleZones()
    depth -= 1
    guard nothingHeld, !surface.zonesNeedSettling, surface.partner == nil,
      let finished = surface.closeTransaction()
    else { return false }
    let rewrapped = surface.settleWraps(surface.currentContent)
    if finished.leftPartner, rewrapped == nil { surface.rows.resetItemHeights() }
    let shown = StackShownCache()
    if let layout = surface.settleLayout(
      finished, rewrapped: rewrapped, partner: nil, shown: shown)
    {
      let announcement = surface.settleScrollAndWrites(layout, shown: shown)
      surface.announce(announcement, shown: shown)
    }
    return true
  }

  private static var nothingHeld: Bool { !held.contains { $0.surface != nil } }

  private static func takeReady() -> [MetalTextSurface] {
    let ready = held.compactMap(\.surface).filter { surface in
      surface.pairGroup.allSatisfy { $0.transaction?.held ?? true }
    }
    guard !ready.isEmpty else { return [] }
    held.removeAll { entry in
      entry.surface.map { surface in ready.contains { $0 === surface } } ?? true
    }
    return ready
  }

  private struct HeldSurface {
    weak var surface: MetalTextSurface?
  }

  private static func commit(_ ready: [MetalTextSurface]) {
    committing += 1
    defer { committing -= 1 }
    var surfaces = settleZones(ready)
    for surface in surfaces {
      guard let partner = surface.partner, partner.transaction == nil, partner.wrappingIsStale
      else { continue }
      partner.openTransaction()
      surfaces.append(partner)
    }
    var closings: [Closing] = []
    for surface in ordered(surfaces) {
      guard let finished = surface.closeTransaction() else { continue }
      closings.append(
        Closing(
          surface: surface, finished: finished,
          rewrapped: surface.settleWraps(surface.currentContent)))
    }
    pair(&closings)
    let shown = StackShownCache()
    let layouts = closings.map { closing in
      closing.surface.settleLayout(
        closing.finished, rewrapped: closing.rewrapped, partner: closing.partner, shown: shown)
    }
    let announcements = zip(closings, layouts).map { closing, layout in
      layout.map { closing.surface.settleScrollAndWrites($0, shown: shown) }
    }
    for (closing, announcement) in zip(closings, announcements) {
      if let announcement { closing.surface.announce(announcement, shown: shown) }
    }
  }

  private struct Closing {
    let surface: MetalTextSurface
    var finished: Transaction
    let rewrapped: RowLayout?

    var isAnchored: Bool { finished.anchor != nil || rewrapped != nil }
    var partner: PartnerRows?
  }

  private static func pair(_ closings: inout [Closing]) {
    for index in closings.indices {
      let surface = closings[index].surface
      let finished = closings[index].finished
      guard let partner = surface.partner else {
        if finished.leftPartner, closings[index].rewrapped == nil {
          surface.rows.resetItemHeights()
        }
        continue
      }
      let other = closings.firstIndex { $0.surface === partner }
      if let other, other < index { continue }
      let before = (surface.rows, partner.rows)
      surface.pair(
        with: partner,
        changes: (changes(closings[index]), other.map { changes(closings[$0]) } ?? Unpaired()))
      closings[index].partner = PartnerRows(
        before: other.map { origin(closings[$0], before.1) } ?? before.1, now: partner.rows)
      let mine = PartnerRows(before: origin(closings[index], before.0), now: surface.rows)
      let anchored = closings[index].isAnchored
      if let other {
        closings[other].partner = mine
        if closings[other].isAnchored, !anchored, surface.rows.version != before.0.version {
          closings[index].finished.anchor = before.0
        }
        if anchored, !closings[other].isAnchored, partner.rows.version != before.1.version {
          closings[other].finished.anchor = before.1
        }
      } else if partner.rows.version != before.1.version {
        partner.openTransaction()
        if var finished = partner.closeTransaction() {
          if anchored { finished.anchor = before.1 }
          closings.append(
            Closing(surface: partner, finished: finished, rewrapped: nil, partner: mine))
        }
      }
    }
  }

  private static func changes(_ closing: Closing) -> Unpaired {
    var unpaired = closing.finished.unpaired
    if closing.rewrapped != nil { unpaired.all = true }
    return unpaired
  }

  private static func origin(_ closing: Closing, _ paired: RowLayout) -> RowLayout {
    closing.finished.anchor ?? closing.rewrapped ?? paired
  }

  private static func settleZones(_ ready: [MetalTextSurface]) -> [MetalTextSurface] {
    depth += 1
    defer { depth -= 1 }
    var surfaces = ready
    var settled = 0
    while true {
      for surface in surfaces[settled...] {
        surface.settleFoldEntry()
        surface.settleZones()
      }
      settled = surfaces.count
      surfaces += takeReady()
      guard settled == surfaces.count else { continue }
      let unsettled = surfaces.filter(\.zonesNeedSettling)
      guard !unsettled.isEmpty else { return surfaces }
      for surface in unsettled { surface.settleZones() }
    }
  }

  private static func ordered(_ surfaces: [MetalTextSurface]) -> [MetalTextSurface] {
    var result: [MetalTextSurface] = []
    for surface in surfaces where !result.contains(where: { $0 === surface }) {
      result += surface.pairGroup.filter { member in
        surfaces.contains { $0 === member }
      }
    }
    return result
  }
}
