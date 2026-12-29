import AppKit

final class CompletionController: SurfaceFrontView<CompletionList> {
  private let model = CompletionListModel()

  private(set) var buffer = ""
  private(set) var replaceStart = 0
  private(set) var replaceEnd = 0
  private(set) var scopes = CompletionLearning.LearningScopes(staticScope: "", dynamicScope: "")

  init(translucency: ChromeTranslucency) {
    super.init(rootView: CompletionList(model: model, translucency: translucency))
  }
  required init?(coder: NSCoder) { fatalError("not supported") }

  func update(
    buffer: String, result: CompletionResult, replaceStart: Int, replaceEnd: Int
  ) {
    let scopes = CompletionLearning.scopes(commandPath: result.commandPath)
    let ranked = CompletionLearning.shared.rank(
      result.choices, query: result.query, scopes: scopes, now: Date().timeIntervalSince1970)
    let ordered = CompletionList.displayOrdered(ranked)
    self.buffer = buffer
    self.replaceStart = replaceStart
    self.replaceEnd = replaceEnd
    self.scopes = scopes
    model.choices = ordered
    model.selected = 0
    model.query = result.query
  }

  func moveSelection(_ delta: Int) {
    guard !model.choices.isEmpty else { return }
    model.selected = (model.selected + delta + model.choices.count) % model.choices.count
  }

  func jumpSelection(_ d: Int) {
    guard !model.choices.isEmpty else { return }
    model.selected = d < 0 ? 0 : model.choices.count - 1
  }

  var current: CompletionChoice? {
    model.choices.indices.contains(model.selected) ? model.choices[model.selected] : nil
  }

  var selectedDetail: CompletionDetail? {
    guard let choice = current, !choice.description.isEmpty else { return nil }
    return CompletionDetail(
      name: choice.value, kind: CompletionKind.from(choice.type), description: choice.description)
  }
}
