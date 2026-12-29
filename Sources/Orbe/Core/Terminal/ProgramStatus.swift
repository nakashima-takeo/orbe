import GhosttyKit

struct ProgramStatus: Equatable {
  enum State: Equatable {
    case idle, working, done, blocked, error, clear
  }

  enum Kind: Equatable {
    case permission, question, auth
  }

  var state: State
  var kind: Kind?
  var id: String?
  var app: String?
  var message: String?
}

extension ProgramStatus {
  init?(_ report: ghostty_action_program_status_s) {
    guard let state = State(report.state) else { return nil }
    self.state = state
    kind = Kind(report.kind)
    id = report.id.map { String(cString: $0) }
    app = report.app.map { String(cString: $0) }
    message = report.message.map { String(cString: $0) }
  }
}

extension ProgramStatus.State {
  init?(_ state: ghostty_action_program_status_state_e) {
    switch state {
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_IDLE: self = .idle
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_WORKING: self = .working
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_DONE: self = .done
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_BLOCKED: self = .blocked
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_ERROR: self = .error
    case GHOSTTY_ACTION_PROGRAM_STATUS_STATE_CLEAR: self = .clear
    default: return nil
    }
  }
}

extension ProgramStatus.Kind {
  init?(_ kind: ghostty_action_program_status_kind_e) {
    switch kind {
    case GHOSTTY_ACTION_PROGRAM_STATUS_KIND_PERMISSION: self = .permission
    case GHOSTTY_ACTION_PROGRAM_STATUS_KIND_QUESTION: self = .question
    case GHOSTTY_ACTION_PROGRAM_STATUS_KIND_AUTH: self = .auth
    default: return nil
    }
  }
}
