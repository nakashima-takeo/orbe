import Foundation

/// 発言ジャンプバーの独立観測モデル。スクロール同期・着地ハイライトの更新で、ストリーム全体ではなく
/// バーと発話カード末端だけが再評価されるよう `HarnessStreamModel` から分離して所有する。
@MainActor
@Observable
final class HarnessTurnSpineModel {
  /// 着地ハイライトの点灯保持時間（スクロール時間 `Theme.Motion.base` を上回る）。
  static let landingHoldDuration: TimeInterval = 0.25

  private(set) var sessionId: String?
  private(set) var items: [HarnessTurnSpineItem] = []
  private(set) var activeTurnIndex: Int?
  private(set) var landingHighlight: HarnessTurnLandingHighlight?
  /// 静的プレビューとテストで、特定ターンのホバー状態（強調とプレビューカード）を固定する。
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

  /// 発話カードを点灯し、保持 → フェード → 消灯を単一タスクで直列に進める。静的プレビューは点灯のまま止める。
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

  /// 非ストリーム遷移時に全状態を消す。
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
