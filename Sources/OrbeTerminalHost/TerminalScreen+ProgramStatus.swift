import GhosttyVt
import OrbeTerminalCore
import OrbeTerminalWire

extension TerminalScreen {
  func observeProgramStatus() {
    let status: GhosttyTerminalProgramStatusFn = { _, userdata, report in
      guard let report = report?.pointee, report.id.len == 0, let status = ProgramStatus(report)
      else { return }
      TerminalScreen.from(userdata).onEvent?(.programStatus(status))
    }
    set(GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, toFunction: status)
    let prompt: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
      guard event?.pointee.kind == GHOSTTY_SEMANTIC_PROMPT_COMMAND_END else { return }
      TerminalScreen.from(userdata).onEvent?(.programStatus(ProgramStatus(state: .clear)))
    }
    set(GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, toFunction: prompt)
  }
}

extension ProgramStatus {
  fileprivate init?(_ report: GhosttyTerminalProgramStatus) {
    guard let state = State(report.state) else { return nil }
    self.init(
      state: state, kind: Kind(report.kind), app: Self.text(report.app),
      message: Self.text(report.message))
  }

  // プログラムが送らなかった項目は、長さ 0 で届く。
  private static func text(_ string: GhosttyString) -> String? {
    guard string.len > 0 else { return nil }
    return String(repairing: Array(UnsafeBufferPointer(start: string.ptr, count: string.len)))
  }
}

extension ProgramStatus.State {
  fileprivate init?(_ state: GhosttyProgramStatusState) {
    switch state {
    case GHOSTTY_PROGRAM_STATUS_STATE_IDLE: self = .idle
    case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: self = .working
    case GHOSTTY_PROGRAM_STATUS_STATE_DONE: self = .done
    case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED: self = .blocked
    case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: self = .error
    case GHOSTTY_PROGRAM_STATUS_STATE_CLEAR: self = .clear
    default: return nil
    }
  }
}

extension ProgramStatus.Kind {
  fileprivate init?(_ kind: GhosttyProgramStatusKind) {
    switch kind {
    case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: self = .permission
    case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION: self = .question
    case GHOSTTY_PROGRAM_STATUS_KIND_AUTH: self = .auth
    default: return nil
    }
  }
}
