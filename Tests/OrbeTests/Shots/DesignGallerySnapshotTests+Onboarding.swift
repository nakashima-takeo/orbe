import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderOnboardingSnapshots(dir: URL, cardSize: NSSize) throws {
    let selectModel = OnboardingModel()
    selectModel.agentCommands = ["claude", "codex", "agy"]
    selectModel.selected = 0
    try writePNG(
      onboardingSnapshot(selectModel), size: cardSize, name: "onboarding_select.png", dir: dir)

    let detectingModel = OnboardingModel()
    detectingModel.detecting = true
    try writePNG(
      onboardingSnapshot(detectingModel), size: cardSize, name: "onboarding_detecting.png", dir: dir
    )

    let installModel = OnboardingModel()
    installModel.agentCommands = ["claude", "codex", "agy"]
    installModel.phase = .installing
    installModel.statuses = ["claude": .done, "codex": .installing, "agy": .failed]
    try writePNG(
      onboardingSnapshot(installModel), size: cardSize, name: "onboarding_installing.png", dir: dir)

    try writePNG(
      languageSelectSnapshot(.ja), size: cardSize, name: "language_select_ja.png", dir: dir)
    try writePNG(
      languageSelectSnapshot(.en), size: cardSize, name: "language_select_en.png", dir: dir)
  }
}
