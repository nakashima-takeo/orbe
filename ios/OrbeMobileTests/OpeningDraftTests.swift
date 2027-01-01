import Foundation
import Testing

@testable import OrbeMobile

@MainActor struct OpeningDraftTests {
  let workspace = WorkspaceRef(mac: SampleData.macBookPro, id: SampleData.core.id)
  let issue = SampleData.lostInstruction

  @Test("始める場所を選び直したとき、同じ候補なら、中身が変わっていても同じ ID で送り直し、別の場所なら ID を替える")
  func keepsAttemptForSameSource() {
    var opening = Opening(text: "直して", place: .source(issue))
    let attempt = opening.attempt()
    var updated = issue
    updated.title = "変わった題"
    opening.choose(.source(updated))
    #expect(opening.place == .source(updated))
    #expect(opening.attempt() == attempt)
    opening.choose(.folder)
    #expect(opening.attempt() != attempt)
  }

  @Test("新しい会話を書いている間に workspace が閉じられると、送信できない理由を示し、書いた文は残す") func explainsClosedWorkspace() {
    let macs = SampleMacs(SampleData(now: .now))
    let state = AppState(macs: macs)
    let target = Opening.Target.new(in: workspace)
    state.open(.newConversation(workspace))
    state[opening: target].text = "直して"
    #expect(state.reason(for: target) == nil)
    macs.update(workspace.mac) { $0.workspaces.removeAll { $0.id == workspace.id } }
    #expect(state.reason(for: target) == "ワークスペースが閉じられているため、送信できません。")
    #expect(state[opening: target].text == "直して")
  }
}
