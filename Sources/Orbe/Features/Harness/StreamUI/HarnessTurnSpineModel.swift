import Foundation

@MainActor
@Observable
final class HarnessTurnSpineModel {
  static let landingHoldDuration: TimeInterval = 0.25

  private(set) var sessionId: String?
  private(set) var items: [HarnessTurnSpineItem] = []
  private(set) var activeTurnIndex: Int?
  private(set) var landingHighlight: HarnessTurnLandingHighlight?
  var forcedPreviewTurnId: String?

  @ObservationIgnored private var highlightSerial: UInt64 = 0
  @ObservationIgnored private var highlightTask: Task<Void, Never>?

  deinit {
    highlightTask?.cancel()
  }

  func update(sessionId: String, items: [HarnessTurnSpineItem]) {
    if self.sessionId != sessionId {
      self.sessionId = sessionId
      clearHighlight()
    }
    if self.items != items {
      self.items = items
    }
  }

  func setActiveTurnIndex(_ index: Int?) {
    if activeTurnIndex != index {
      activeTurnIndex = index
    }
  }

  func triggerLandingHighlight(anchorId: String, isStaticPreview: Bool) {
    highlightTask?.cancel()
    highlightTask = nil
    highlightSerial &+= 1
    let serial = highlightSerial
    landingHighlight = HarnessTurnLandingHighlight(anchorId: anchorId, serial: serial, phase: .lit)
    guard !isStaticPreview else { return }
    let hold = Self.landingHoldDuration
    let fade = Theme.Motion.harnessTurnLandingHighlight - hold
    highlightTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(hold))
      guard !Task.isCancelled, let self, self.highlightSerial == serial else { return }
      self.landingHighlight = HarnessTurnLandingHighlight(
        anchorId: anchorId, serial: serial, phase: .fading(startedAt: Date(), duration: fade))
      try? await Task.sleep(for: .seconds(fade))
      guard !Task.isCancelled, self.highlightSerial == serial else { return }
      self.landingHighlight = nil
      self.highlightTask = nil
    }
  }

  func clearHighlight() {
    highlightTask?.cancel()
    highlightTask = nil
    if landingHighlight != nil {
      landingHighlight = nil
    }
  }

  func clear() {
    clearHighlight()
    if sessionId != nil {
      sessionId = nil
    }
    if !items.isEmpty {
      items = []
    }
    setActiveTurnIndex(nil)
  }

  func cancelBackgroundWork() {
    clearHighlight()
  }
}
