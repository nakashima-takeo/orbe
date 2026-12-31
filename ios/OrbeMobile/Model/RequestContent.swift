enum RequestContent: Equatable, Sendable {
  case questions([Question], choices: [Choice])
  case permission(Permission)
  case plan(markdown: String, choices: [Choice])

  var choices: [Choice] {
    switch self {
    case .questions(_, let choices), .plan(_, let choices): choices
    case .permission(let permission): permission.choices
    }
  }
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
}

struct Choice: Identifiable, Hashable, Sendable {
  enum Kind: Sendable {
    case allowOnce, allowAlways, reject, interrupt, other
  }

  let id: String
  var label: String
  var kind: Kind
  var requiresText = false
}

struct Permission: Equatable, Sendable {
  var title: String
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
  enum Value: Equatable, Sendable {
    case option(Question.Option.ID)
    case text(String)
  }

  let question: Question.ID
  let value: Value
}
