import Foundation

extension SampleData {
  static let lostStart = StartRef(mac: macBookPro, id: UUID())
  static let wordingStart = StartRef(mac: macBookPro, id: UUID())

  static let startsInProgress = [
    Mac.Start(
      id: lostStart.id, workspaceID: core.id, agent: "claude", state: .starting,
      number: lostInstruction.number, name: lostInstruction.title,
      excerpt: lostInstruction.prompt),
    Mac.Start(
      id: wordingStart.id, workspaceID: core.id, agent: "claude", state: .starting,
      excerpt: wordingPrompt),
  ]

  private static let wordingPrompt = "設定画面の文言を見直し、表記をそろえてください。"
}
