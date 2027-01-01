enum RequestContent: Equatable, Sendable {
  case questions(Questions)
  case permission(Permission)
  case plan(Plan)

  var choices: [Choice] {
    switch self {
    case .questions(let questions): questions.choices
    case .permission(let permission): permission.choices
    case .plan(let plan): plan.choices
    }
  }
}

struct Questions: Equatable, Sendable {
  var folder: String?
  var items: [Question]
  var choices: [Choice]
}

struct Question: Identifiable, Hashable, Sendable {
  struct Option: Identifiable, Hashable, Sendable {
    let id: String
    var label: String
    var description: String
  }

  let id: String
  var header: String
  var body: String
  var options: [Option]
  var allowsFreeText: Bool
  var allowsMultiple = false
}

struct Choice: Identifiable, Hashable, Sendable {
  enum Kind: Sendable {
    case allowOnce, allowAlways, reject, interrupt, other
  }

  let id: String
  var label: String
  var kind: Kind
  var description: String?
  var requiresText = false
}

struct Plan: Equatable, Sendable {
  var folder: String?
  var body: Excerpt
  var choices: [Choice]
}

struct Permission: Equatable, Sendable {
  var title: String
  var folder: String?
  var materials: [Material]
  var omittedMaterials = 0
  var choices: [Choice]
}

enum Material: Equatable, Sendable {
  case command(Excerpt)
  case text(Excerpt)
  case arguments(Excerpt)
  case diff(Diff)
}

struct Excerpt: Equatable, Sendable {
  var text: String
  var isTruncated = false
}

struct Diff: Equatable, Sendable {
  enum Row: Equatable, Sendable {
    case context(String)
    case added(String)
    case removed(String)
    case skipped(Int)
  }

  struct Changes: Equatable, Sendable {
    var added: Int
    var removed: Int
    var rows: [Row]
  }

  var path: String
  var isTruncated = false
  var changes: Changes?
}

enum Answer: Equatable, Sendable {
  case choice(Choice.ID, text: String? = nil)
  case questions([QuestionAnswer])
}

struct QuestionAnswer: Equatable, Sendable {
  let question: Question.ID
  var options: [Question.Option.ID] = []
  var text: String?
}
