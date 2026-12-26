import Foundation

@testable import Orbe

extension DesignSceneFixtures {
  nonisolated static func harnessSampleCLICommands() -> [HarnessACPAvailableCommand] {
    let named: [(String, String)] = [
      ("compact", "Free up context by summarizing the conversation so far"),
      ("model", "Set the AI model for Claude Code"),
      ("review", "Review a pull request"),
      (
        "security-review", "Complete a security review of the pending changes on the current branch"
      ),
      ("init", "Initialize a new CLAUDE.md file with codebase documentation"),
      ("pr-summary", "プルリクエストの変更点を、レビュー担当者向けに要約する"),
      (
        "platform-tools:generate-localized-release-notes-for-every-supported-region",
        "リリースノートを、対応している地域の言語ごとに生成し、用語集と照合してから、公開前の確認に出せる形へまとめる"
      ),
      ("release-notes", ""),
      ("config", "Open the settings screen"),
      ("update-config", "Edit the settings file in the current project"),
    ]
    let bundled = (1...58).map {
      ("toolbox:task-\($0)", "Run the bundled maintenance task \($0) for the current project")
    }
    return (named + bundled).map { HarnessACPAvailableCommand(name: $0.0, description: $0.1) }
  }

  static func harnessSlashActions(
    commands: @escaping () -> [HarnessACPAvailableCommand] = { harnessSampleCLICommands() }
  ) -> HarnessStreamActions {
    HarnessStreamActions(
      loadCLICommands: { _, _ in commands() },
      loadTrustedSkills: { _ in harnessSampleSlashSkills() })
  }
}
