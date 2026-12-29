import Foundation
import OrbeEditorCore

extension PrCommentLayer {
  func place(old: (any TextSurface)?, new: any TextSurface) {
    oldSurface = old
    func put(_ zone: PrCommentZone, on surface: any TextSurface) {
      if let primary = zone.primaryComposer, zone.surface !== surface {
        placing?.moved.append((zone, primary))
      }
      zone.surface = surface
    }
    for zone in threads.values {
      guard case .thread(let thread) = zone.subject else { continue }
      put(zone, on: thread.side == .old ? old ?? new : new)
    }
    for placement in Array(held.values) + drafts {
      put(placement.zone, on: placement.version == .old ? old ?? new : new)
    }
  }

  func settlePlacing() {
    guard let placing else { return }
    self.placing = nil
    for (zone, composer) in placing.moved + placing.lost {
      if composer === placing.keyed, placing.zones.contains(where: { $0 === zone }),
        zone.holds(composer)
      {
        zone.surface?.focus(composer.field)
      } else if !composer.isPrimary {
        fieldDidLoseFocus(zone, composer)
      }
    }
    if let motion = placing.failedReveal { onRevealFail(motion) }
  }

  var keyedComposer: PrCommentComposer? {
    guard let key = stack?.keySurface else { return nil }
    for zone in Array(threads.values) + drafts.map(\.zone) where zone.surface === key {
      if let composer = zone.primaryComposer { return composer }
    }
    return nil
  }

  var primaryField: (composer: PrCommentComposer, surface: any TextSurface)? {
    for zone in Array(threads.values) + drafts.map(\.zone) {
      guard let composer = zone.primaryComposer else { continue }
      return zone.surface.map { (composer, $0) }
    }
    return nil
  }

  func fieldFocusDidChange(_ zone: PrCommentZone, _ composer: PrCommentComposer, primary: Bool) {
    guard !primary else { return }
    guard placing == nil else {
      placing?.lost.append((zone, composer))
      return
    }
    fieldDidLoseFocus(zone, composer)
  }

  private func fieldDidLoseFocus(_ zone: PrCommentZone, _ composer: PrCommentComposer) {
    switch zone.subject {
    case .thread(let thread):
      guard state.commentDrafts.threads[thread.id] == nil, zone.primaryComposer == nil,
        release(thread.id, zone)
      else { return }
      onRowsChange(nil)
    case .draft:
      guard !composer.hasText, !zone.isWriting else { return }
      closeDraft(zone)
    }
  }
}
