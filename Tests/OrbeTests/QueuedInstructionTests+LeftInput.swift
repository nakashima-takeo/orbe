import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension QueuedInstructionTests {
  func testACompletionAwayFromTheInputIsNotFollowed() throws {
    let leavesInput = TerminalReport.programStatus(ProgramStatus(state: .clear), receivedAt: nil)
    let returns = TerminalReport.programStatus(Self.status(.idle), receivedAt: nil)
    let completesAway = [leavesInput, Self.hook("done")]
    let absences: [(name: String, leave: () throws -> Void)] = [
      ("離れた後に完了した", { try self.deliver(completesAway) }),
      (
        "離れた後に完了し、開き直した",
        {
          try self.deliver(completesAway)
          try self.reopen()
        }
      ),
      ("完了した後に離れた", { try self.deliver(Self.completes + [leavesInput]) }),
      (
        "完了した直後にシェルに戻った",
        {
          try self.terminal().isAtPrompt = true
          try self.deliver(Self.completes)
          try self.deliver([.commandEnd(receivedAt: nil)])
          try self.terminal().isAtPrompt = false
        }
      ),
    ]
    let nexts: [(reports: [TerminalReport], inputs: [TabTerminalFake.Input])] = [
      (Self.begins + Self.completes, [.text("次"), enter]), ([Self.hook("idle", "s-2")], []),
    ]
    for (name, leave) in absences {
      for (reports, inputs) in nexts {
        start()
        let conversation = try conversation()
        try deliver(Self.begins)
        try queue("次", for: conversation)

        try leave()
        try deliver([returns])
        try terminal().onEvent?(.inputReady)
        XCTAssertEqual(try terminal().inputs, [], name)
        XCTAssertEqual(queued(conversation), ["次"], name)

        try deliver(reports)
        XCTAssertEqual(try terminal().inputs, inputs, name)
        XCTAssertEqual(queued(conversation), [], name)
      }
    }
  }
}
