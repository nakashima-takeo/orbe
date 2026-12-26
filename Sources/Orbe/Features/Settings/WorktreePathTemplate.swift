import Foundation

enum WorktreePathTemplate {
  static let placeholders = ["{repo_path}", "{parent}", "{repo}", "{slug}"]
  static let defaultTemplate = "{parent}/{repo}-worktrees/{slug}"

  struct Preset {
    let template: String
    let labelKey: L10nKey
  }

  static let presets: [Preset] = [
    Preset(template: defaultTemplate, labelKey: .settingsWorktreeDirPresetSibling),
    Preset(template: "~/worktrees/{repo}/{slug}", labelKey: .settingsWorktreeDirPresetHome),
    Preset(template: "{repo_path}/.worktrees/{slug}", labelKey: .settingsWorktreeDirPresetInside),
    Preset(template: "{parent}/{repo}-{slug}", labelKey: .settingsWorktreeDirPresetFlat),
  ]

  enum ValidationError: Equatable {
    case unknownToken(String)
    case missingSlug
    case notAbsolute
  }

  static func validate(_ template: String) -> ValidationError? {
    var rest = template.unicodeScalars[...]
    while let open = rest.firstIndex(of: "{") {
      let fromOpen = rest[open...]
      guard let close = fromOpen.firstIndex(of: "}") else {
        return .unknownToken(String(fromOpen))
      }
      let token = String(fromOpen[...close])
      guard placeholders.contains(token) else { return .unknownToken(token) }
      rest = fromOpen[fromOpen.index(after: close)...]
    }
    guard template.range(of: "{slug}", options: .literal) != nil else { return .missingSlug }
    guard
      resolve(template: template, repoPath: "/parent/repo", slug: "slug").utf8.first
        == UInt8(ascii: "/")
    else { return .notAbsolute }
    return nil
  }

  static func distinguishesRepository(_ template: String) -> Bool {
    template.range(of: "{repo}", options: .literal) != nil
      || template.range(of: "{repo_path}", options: .literal) != nil
  }

  static func slug(forBranch name: String) -> String {
    name.replacingOccurrences(of: "/", with: "-", options: .literal)
  }

  static func resolve(template: String, repoPath: String, slug: String) -> String {
    let base = lexicallyStandardized(repoPath)
    let path = base as NSString
    let replaced =
      template
      .replacingOccurrences(of: "{repo_path}", with: base, options: .literal)
      .replacingOccurrences(of: "{parent}", with: path.deletingLastPathComponent, options: .literal)
      .replacingOccurrences(of: "{repo}", with: path.lastPathComponent, options: .literal)
      .replacingOccurrences(of: "{slug}", with: slug, options: .literal)
    return lexicallyStandardized((replaced as NSString).expandingTildeInPath)
  }

  static func lexicallyStandardized(_ path: String) -> String {
    let isAbsolute = path.utf8.first == UInt8(ascii: "/")
    var components: [String] = []
    for raw in path.unicodeScalars.split(separator: "/") {
      let component = String(raw)
      if component == "." { continue }
      if component == ".." {
        if let last = components.last, last != ".." {
          components.removeLast()
        } else if !isAbsolute {
          components.append("..")
        }
      } else {
        components.append(component)
      }
    }
    return (isAbsolute ? "/" : "") + components.joined(separator: "/")
  }
}
