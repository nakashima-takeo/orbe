import XCTest

@testable import Orbe

@MainActor
final class OnboardingActivateTests: OrbeTestCase {

  func testRowTapSelectsAndBegins() {
    let m = OnboardingModel()
    m.agentCommands = ["claude", "codex", "agy"]
    var began = 0
    m.onBegin = { began += 1 }
    m.activate(at: 2)
    XCTAssertEqual(m.selected, 2, "タップ行がデフォルト選択になる")
    XCTAssertEqual(began, 1, "同じタップで確定まで進む")
  }

  func testRowTapBlockedWhileDetecting() {
    let m = OnboardingModel()
    m.agentCommands = ["claude"]
    m.detecting = true
    var began = 0
    m.onBegin = { began += 1 }
    m.activate(at: 0)
    XCTAssertEqual(began, 0, "検出中は ↵ と同様に確定しない")
  }

  func testRowTapBlockedWhileInstalling() {
    let m = OnboardingModel()
    m.agentCommands = ["claude", "codex"]
    m.beginInstalling()
    var began = 0
    m.onBegin = { began += 1 }
    m.activate(at: 1)
    XCTAssertEqual(began, 0, "導入フェーズには選択行が無く確定もしない")
  }

  func testLanguageRowTapConfirmsThatRow() {
    let m = LanguageSelectModel(current: Language.allCases[0])
    var confirmed: Language?
    m.onConfirm = { confirmed = $0 }
    let target = Language.allCases.count - 1
    m.activate(at: target)
    XCTAssertEqual(m.selected, target)
    XCTAssertEqual(confirmed, Language.allCases[target], "タップした行の言語で確定する")
  }
}
