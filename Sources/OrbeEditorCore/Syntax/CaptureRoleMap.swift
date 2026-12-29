public enum CaptureRoleMap {
  public static func role(for captureName: String) -> SyntaxRole? {
    var components = captureName.split(separator: ".").map(String.init)
    while !components.isEmpty {
      if let role = table[components.joined(separator: ".")] { return role }
      components.removeLast()
    }
    return nil
  }

  private static let table: [String: SyntaxRole] = [
    "keyword.control": .keywordControl,
    "keyword.return": .keywordControl,
    "keyword.conditional": .keywordControl,
    "keyword.repeat": .keywordControl,
    "keyword.import": .keywordControl,
    "keyword.include": .keywordControl,
    "keyword.exception": .keywordControl,
    "keyword.coroutine": .keywordControl,
    "conditional": .keywordControl,
    "repeat": .keywordControl,
    "include": .keywordControl,
    "exception": .keywordControl,
    "keyword": .keyword,
    "storage": .keyword,
    "constant.builtin": .keyword,
    "boolean": .keyword,
    "attribute": .keyword,
    "tag": .keyword,
    "tag.attribute": .variable,
    "markup.heading": .keyword,
    "text.title": .keyword,
    "type": .type,
    "constructor": .type,
    "namespace": .type,
    "module": .type,
    "function": .function,
    "method": .function,
    "string": .string,
    "escape": .string,
    "character": .string,
    "markup.raw": .string,
    "text.literal": .string,
    "comment": .comment,
    "variable": .variable,
    "parameter": .variable,
    "property": .variable,
    "field": .variable,
    "markup.link": .variable,
    "text.uri": .variable,
    "text.reference": .variable,
    "punctuation": .punctuation,
    "operator": .punctuation,
    "delimiter": .punctuation,
    "markup.list": .punctuation,
  ]
}
