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
    var rest = Substring(template)
    while let open = rest.firstIndex(of: "{") {
      let fromOpen = rest[open...]
      guard let close = fromOpen.firstIndex(of: "}") else {
        return .unknownToken(String(fromOpen))
      }
      let token = String(fromOpen[...close])
      guard placeholders.contains(token) else { return .unknownToken(token) }
      rest = fromOpen[fromOpen.index(after: close)...]
    }
    guard template.contains("{slug}") else { return .missingSlug }
    guard resolve(template: template, repoPath: "/parent/repo", slug: "slug").hasPrefix("/")
    else { return .notAbsolute }
    return nil
  }

  static func distinguishesRepository(_ template: String) -> Bool {
    template.contains("{repo}") || template.contains("{repo_path}")
  }

  static func slug(forBranch name: String) -> String {
    name.replacingOccurrences(of: "/", with: "-")
  }

  static func resolve(template: String, repoPath: String, slug: String) -> String {
    let base = lexicallyStandardized(repoPath)
    let path = base as NSString
    let replaced =
      template
      .replacingOccurrences(of: "{repo_path}", with: base)
      .replacingOccurrences(of: "{parent}", with: path.deletingLastPathComponent)
      .replacingOccurrences(of: "{repo}", with: path.lastPathComponent)
      .replacingOccurrences(of: "{slug}", with: slug)
    return lexicallyStandardized((replaced as NSString).expandingTildeInPath)
  }

  static func lexicallyStandardized(_ path: String) -> String {
    let isAbsolute = path.hasPrefix("/")
    var components: [String] = []
    for component in path.split(separator: "/") where component != "." {
      if component == ".." {
        if let last = components.last, last != ".." {
          components.removeLast()
        } else if !isAbsolute {
          components.append("..")
        }
      } else {
        components.append(String(component))
      }
    }
    return (isAbsolute ? "/" : "") + components.joined(separator: "/")
  }
}
