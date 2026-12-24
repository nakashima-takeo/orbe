import OrbeSound
import XCTest

@testable import Orbe

/// 「鳴らすか・何を鳴らすか」の判断（純関数）。選択 × イベント × 同一化トグル ×
/// カスタム音源の有無 × オンオフ × 音量の全組み合わせを固定する。
final class AgentSoundDecisionTests: OrbeTestCase {

  private func source(_ file: String) -> CustomSoundSource {
    CustomSoundSource(file: file, name: file, duration: 1.5)
  }

  private func settings(
    sound: AgentSoundChoice? = nil, volume: Int? = nil, enabled: Bool? = nil,
    customDone: CustomSoundSource? = nil, customWaiting: CustomSoundSource? = nil,
    waitingSameAsDone: Bool? = nil
  ) -> EffectiveSettings {
    var layer = SettingsLayer()
    layer[SettingKeys.notificationSound] = sound
    layer[SettingKeys.notificationSoundVolume] = volume
    layer[SettingKeys.notificationSoundEnabled] = enabled
    layer[SettingKeys.notificationSoundCustomDone] = customDone
    layer[SettingKeys.notificationSoundCustomWaiting] = customWaiting
    layer[SettingKeys.notificationSoundCustomWaitingSameAsDone] = waitingSameAsDone
    return EffectiveSettings(layer)
  }

  /// 知らせは waiting / done だけが鳴る。working / idle / clear・未知の状態は鳴らさない。
  func testNotificationSoundsOnlyOnWaitingAndDone() {
    func notification(_ state: String) -> WindowController.ChromeNotification {
      let row = AttentionRow(
        tabId: 1, workspaceName: "ws", tabTitle: "tab", state: state, message: nil,
        stateChangedAt: Date())
      return .init(content: .tab(row), settings: settings())
    }
    XCTAssertEqual(notification("done").soundEvent, .done)
    XCTAssertEqual(notification("waiting").soundEvent, .waiting)
    for state in ["working", "idle", "clear", "dormant", ""] {
      XCTAssertNil(notification(state).soundEvent, state)
    }
  }

  /// 通知音オフは、状態にかかわらず鳴らさない。
  func testDisabledNeverSounds() {
    for event in AgentSoundEvent.allCases {
      XCTAssertNil(
        AgentSoundDecision.plan(event: event, settings: settings(enabled: false)), "\(event)")
    }
  }

  /// 音量は「鳴らすか」を左右しない——下限 5% でも鳴り、黙らせるのはオン/オフだけ。
  func testVolumeNeverSuppressesSound() {
    for volume in [5, 100] {
      XCTAssertEqual(
        AgentSoundDecision.plan(event: .done, settings: settings(volume: volume))?.volume, volume)
    }
  }

  /// 設定した案と音量がそのまま計画に載る。
  func testPlanCarriesConfiguredFamilyAndVolume() {
    let plan = AgentSoundDecision.plan(
      event: .waiting, settings: settings(sound: .preset(.steel), volume: 35, enabled: true))
    XCTAssertEqual(
      plan, AgentSoundDecision.Plan(source: .synth(.steel), event: .waiting, volume: 35))
  }

  // MARK: - カスタム音源の解決マトリクス

  /// `custom` × event × 同一化トグル × 設定の有無の総当たり。
  /// トグルが左右するのは**どのファイルを引くか**だけで、未設定時の落とし先は常に同 event。
  func testCustomSourceMatrix() {
    let done = source("done.wav")
    let waiting = source("waiting.wav")
    for event in AgentSoundEvent.allCases {
      for sameAsDone in [true, false] {
        for hasDone in [true, false] {
          for hasWaiting in [true, false] {
            let plan = AgentSoundDecision.plan(
              event: event,
              settings: settings(
                sound: .custom, customDone: hasDone ? done : nil,
                customWaiting: hasWaiting ? waiting : nil, waitingSameAsDone: sameAsDone))
            let usesDoneFile = event == .done || sameAsDone
            let available = usesDoneFile ? hasDone : hasWaiting
            let expected: ResolvedSource =
              available
              ? .imported(file: usesDoneFile ? done.file : waiting.file)
              : .synth(NotificationSound.default)
            let label = "\(event)/same=\(sameAsDone)/done=\(hasDone)/waiting=\(hasWaiting)"
            XCTAssertEqual(plan?.source, expected, label)
            XCTAssertEqual(plan?.event, event, "\(label): 同一化しても、鳴らす event は替わらない")
          }
        }
      }
    }
  }
}
