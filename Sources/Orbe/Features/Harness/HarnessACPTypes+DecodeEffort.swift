extension HarnessACPDecode {
  static func modelEfforts(_ array: [HarnessJSONValue]) -> [String: HarnessEffortCandidates] {
    let model = array.first { $0["category"]?.stringValue == "model" }
    let current = model?["currentValue"]?.stringValue
    let reported = HarnessReportedEffort(configOptions(array))?.options ?? []
    var efforts: [String: HarnessEffortCandidates] = [:]
    for option in selectOptions(model?["options"]?.arrayValue ?? []) {
      guard let id = option["value"]?.stringValue, HarnessIdentifier.isValidModelName(id) else {
        continue
      }
      let declared = option["_meta"]?["jetbrains"]?["air"]?["reasoningEfforts"]
      let values = (declared?["values"]?.arrayValue ?? []).compactMap(\.stringValue)
        .filter(HarnessIdentifier.isValidModelName)
      efforts[id] = HarnessEffortCandidates(
        options: values.map {
          HarnessEffortOption(
            value: $0, detail: id == current ? reported.option($0)?.detail : nil)
        },
        recommended: declared?["recommended"]?.stringValue)
    }
    return efforts.values.contains { !$0.options.isEmpty } ? efforts : [:]
  }
}
