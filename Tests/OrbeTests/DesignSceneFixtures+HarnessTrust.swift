import Foundation

@testable import Orbe

@MainActor
extension DesignSceneFixtures {
  static let harnessTrustFirstInput = "テストが落ちる原因を調べてください。"
  static let harnessTrustLongFolder =
    "~/Downloads/archives/2026/quarterly-dependency-audit/third-party/"
    + "vendor-supplied-sample-applications/ios-and-macos/some-library-with-a-very-long-name-2.14.0"

  nonisolated static func harnessTrustTarget(
    _ folder: String = "~/Downloads/some-library", kind: HarnessRepositoryScopeKind = .git
  ) -> HarnessRepositoryTarget {
    let path = (folder as NSString).expandingTildeInPath
    return HarnessRepositoryTarget(
      folder: path, worktreeRoot: path,
      scope: HarnessRepositoryScope(kind: kind, path: kind == .git ? path + "/.git" : path)!)
  }

  static func harnessTrustFreshModel(
    target: HarnessRepositoryTarget = harnessTrustTarget(), usageStore: HarnessUsageStore? = nil,
    actions: HarnessStreamActions = .none, localization: LocalizationStore = .init(language: .ja)
  ) -> HarnessStreamModel {
    HarnessStreamModel.preview(
      screenMode: .draft(banner: nil), cwd: target.folder, previewNow: designOpenedAt,
      usageStore: usageStore ?? harnessPreviewUsageStore(),
      workingLocation: harnessTrustWorkingLocation(target),
      fresh: .init(
        presentation: harnessDraftPresentation(
          kind: .claude, model: "opus-5-6", available: Set(HarnessAgentKind.allCases)),
        isFailure: true, composerDraft: harnessTrustFirstInput),
      trustRequest: HarnessTrustRequest(target: target, start: .fresh),
      actions: actions, localization: localization)
  }

  static func harnessTrustResumeModel() -> HarnessStreamModel {
    let target = harnessTrustTarget()
    return HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: target.folder,
      sessions: [
        HarnessStreamSessionSummary(
          id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
          model: "opus-5-6", state: .idle)
      ],
      entriesBySession: [
        "s1": [
          .delivered(items: [
            HarnessDeliveredItem(
              kind: .human, summary: "README の誤字を直してください。", shown: "README の誤字を直してください。")
          ]),
          .message(text: "3 か所を直しました。"),
        ]
      ],
      previewNow: designOpenedAt, usageStore: harnessPreviewUsageStore(),
      workingLocation: harnessTrustWorkingLocation(target),
      trustRequest: HarnessTrustRequest(target: target, start: .resume),
      localization: LocalizationStore(language: .ja))
  }

  static func harnessTrustWorkingLocation(_ target: HarnessRepositoryTarget)
    -> HarnessWorkingLocation
  {
    HarnessWorkingLocation.make(
      cwd: target.folder, worktreeRoot: target.worktreeRoot,
      branch: target.scope.kind == .git ? "main" : nil, home: NSHomeDirectory())
  }
}
