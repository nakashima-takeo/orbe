import OrbeRemoteWire

extension RequestContent {
  init?(_ content: RemoteRequestContent) {
    let choices = content.choices.map(Choice.init)
    let materials = (content.materials ?? []).compactMap(Material.init)
    let omitted =
      (content.omittedMaterials ?? 0) + (content.materials ?? []).count - materials.count
    switch content.kind {
    case "question":
      guard let questions = content.questions, !questions.isEmpty else { return nil }
      self = .questions(
        Questions(
          folder: content.cwd,
          items: questions.enumerated().map {
            Question($1, at: questions.count > 1 ? $0 + 1 : nil)
          }, choices: choices))
    case "permission":
      self = .permission(
        Permission(
          title: content.title ?? "", folder: content.cwd, materials: materials,
          omittedMaterials: omitted, choices: choices))
    case "plan": self = .plan(Plan(content, materials, omitted: omitted, choices))
    default: return nil
    }
  }
}

extension Plan {
  fileprivate init(
    _ content: RemoteRequestContent, _ materials: [Material], omitted: Int, _ choices: [Choice]
  ) {
    let texts = materials.compactMap { if case .text(let text) = $0 { text } else { nil } }
    let hasUnshown = materials.contains { material in
      switch material {
      case .text: false
      // Mac は、計画の本文を含む引数の全体も必ず付ける。
      case .arguments: texts.isEmpty
      case .command, .diff: true
      }
    }
    self.init(
      folder: content.cwd,
      body: Excerpt(
        text: texts.isEmpty ? content.title ?? "" : texts.map(\.text).joined(separator: "\n\n"),
        isTruncated: omitted > 0 || hasUnshown || texts.contains(where: \.isTruncated)),
      choices: choices)
  }
}

extension Question {
  fileprivate init(_ question: RemoteRequestContent.Question, at number: Int?) {
    self.init(
      id: question.questionId,
      header: question.header ?? number.map { "質問 \($0)" } ?? "質問", body: question.question,
      options: question.options.map {
        Option(id: $0.optionId, label: $0.label, description: $0.description ?? "")
      },
      allowsFreeText: question.freeText, allowsMultiple: question.multiSelect)
  }
}

extension Choice {
  init(_ choice: RemoteRequestContent.Choice) {
    let kind: Kind =
      switch choice.kind {
      case "allow_once": .allowOnce
      case "allow_always": .allowAlways
      case "reject": .reject
      case "interrupt": .interrupt
      default: .other
      }
    self.init(
      id: choice.optionId, label: choice.label, kind: kind, description: choice.description,
      requiresText: choice.requiresText)
  }
}

extension Material {
  init?(_ material: RemoteRequestContent.Material) {
    if material.kind == "diff", let path = material.path {
      self = .diff(Diff(path: path, isTruncated: material.truncated, changes: .init(material)))
      return
    }
    guard let text = material.text else { return nil }
    let excerpt = Excerpt(text: text, isTruncated: material.truncated)
    self =
      switch material.kind {
      case "command": .command(excerpt)
      case "arguments": .arguments(excerpt)
      default: .text(excerpt)
      }
  }
}

extension Diff.Changes {
  fileprivate init?(_ material: RemoteRequestContent.Material) {
    guard let rows = material.rows, let added = material.added, let removed = material.removed
    else { return nil }
    self.init(added: added, removed: removed, rows: rows.compactMap(Diff.Row.init))
  }
}

extension Diff.Row {
  fileprivate init?(_ row: RemoteRequestContent.Row) {
    switch (row.kind, row.text, row.lines) {
    case ("skipped", _, let lines?): self = .skipped(lines)
    case ("added", let text?, _): self = .added(text)
    case ("removed", let text?, _): self = .removed(text)
    case (_, let text?, _): self = .context(text)
    default: return nil
    }
  }
}

extension Answer {
  func remote(to request: Mac.Request.ID) -> RemoteRequestAnswer {
    switch self {
    case .choice(let id, let text):
      RemoteRequestAnswer(requestId: request, optionId: id, text: text)
    case .questions(let answers):
      RemoteRequestAnswer(
        requestId: request,
        answers: answers.map {
          RemoteRequestAnswer.Answer(
            questionId: $0.question, optionIds: $0.options, text: $0.text)
        })
    }
  }
}

extension Conversation {
  init(_ conversation: RemoteConversation) {
    self.init(
      prompt: conversation.prompt.map { Excerpt(text: $0.text, isTruncated: $0.truncated) },
      response: conversation.response.map {
        Response(
          text: Excerpt(text: $0.text, isTruncated: $0.truncated), answersPrompt: $0.answersPrompt)
      })
  }
}

extension StartOption {
  init(_ agent: StartOptions.Agent) {
    self.init(
      id: agent.id, label: agent.id == "harness" ? "ハーネス" : agent.id, isDefault: agent.isDefault)
  }
}
