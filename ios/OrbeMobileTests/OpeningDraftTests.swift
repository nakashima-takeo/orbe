import Testing

@testable import OrbeMobile

@MainActor struct OpeningDraftTests {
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
}
