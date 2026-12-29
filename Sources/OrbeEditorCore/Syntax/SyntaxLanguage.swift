import Foundation
import TreeSitterBash
import TreeSitterCSS
import TreeSitterDockerfile
import TreeSitterGo
import TreeSitterHTML
import TreeSitterJSON
import TreeSitterJavaScript
import TreeSitterMarkdown
import TreeSitterMarkdownInline
import TreeSitterPython
import TreeSitterRust
import TreeSitterSwift
import TreeSitterTOML
import TreeSitterTSX
import TreeSitterTypeScript
import TreeSitterYAML

public enum SyntaxLanguage: String, CaseIterable, Sendable {
  case swift, markdown, json, typescript, javascript, tsx, css, html, python, go, rust, yaml, toml
  case bash, dockerfile

  public static func detect(url: URL) -> SyntaxLanguage? {
    let name = url.lastPathComponent
    if name == "Dockerfile" || name.hasPrefix("Dockerfile.") { return .dockerfile }
    switch url.pathExtension.lowercased() {
    case "swift": return .swift
    case "md", "markdown": return .markdown
    case "json": return .json
    case "ts", "mts", "cts": return .typescript
    case "js", "mjs", "cjs", "jsx": return .javascript
    case "tsx": return .tsx
    case "css": return .css
    case "html", "htm": return .html
    case "py": return .python
    case "go": return .go
    case "rs": return .rust
    case "yaml", "yml": return .yaml
    case "toml": return .toml
    case "sh", "bash", "zsh": return .bash
    case "dockerfile": return .dockerfile
    default: return nil
    }
  }

  var grammar: Grammar {
    switch self {
    case .swift: return .swift
    case .markdown: return .markdown
    case .json: return .json
    case .typescript: return .typescript
    case .javascript: return .javascript
    case .tsx: return .tsx
    case .css: return .css
    case .html: return .html
    case .python: return .python
    case .go: return .go
    case .rust: return .rust
    case .yaml: return .yaml
    case .toml: return .toml
    case .bash: return .bash
    case .dockerfile: return .dockerfile
    }
  }
}

enum Grammar: String, CaseIterable, Sendable {
  case swift, markdown, markdownInline, json, typescript, javascript, tsx, css, html, python, go
  case rust, yaml, toml, bash, dockerfile

  init?(injectionName: String) {
    switch injectionName.lowercased() {
    case "swift": self = .swift
    case "markdown", "md": self = .markdown
    case "markdown_inline": self = .markdownInline
    case "json": self = .json
    case "typescript", "ts", "mts", "cts": self = .typescript
    case "javascript", "js", "mjs", "cjs", "jsx": self = .javascript
    case "tsx": self = .tsx
    case "css": self = .css
    case "html", "htm": self = .html
    case "python", "py": self = .python
    case "go", "golang": self = .go
    case "rust", "rs": self = .rust
    case "yaml", "yml": self = .yaml
    case "toml": self = .toml
    case "bash", "sh", "shell", "zsh": self = .bash
    case "dockerfile", "docker": self = .dockerfile
    default: return nil
    }
  }

  var language: LanguagePointer {
    switch self {
    case .swift: return LanguagePointer(tree_sitter_swift())
    case .markdown: return LanguagePointer(tree_sitter_markdown())
    case .markdownInline: return LanguagePointer(tree_sitter_markdown_inline())
    case .json: return LanguagePointer(tree_sitter_json())
    case .typescript: return LanguagePointer(tree_sitter_typescript())
    case .javascript: return LanguagePointer(tree_sitter_javascript())
    case .tsx: return LanguagePointer(tree_sitter_tsx())
    case .css: return LanguagePointer(tree_sitter_css())
    case .html: return LanguagePointer(tree_sitter_html())
    case .python: return LanguagePointer(tree_sitter_python())
    case .go: return LanguagePointer(tree_sitter_go())
    case .rust: return LanguagePointer(tree_sitter_rust())
    case .yaml: return LanguagePointer(tree_sitter_yaml())
    case .toml: return LanguagePointer(tree_sitter_toml())
    case .bash: return LanguagePointer(tree_sitter_bash())
    case .dockerfile: return LanguagePointer(tree_sitter_dockerfile())
    }
  }

  var reusesTrees: Bool { self != .markdownInline }

  var bundleName: String {
    switch self {
    case .swift: return "TreeSitterSwift_TreeSitterSwift"
    case .markdown: return "TreeSitterMarkdown_TreeSitterMarkdown"
    case .markdownInline: return "TreeSitterMarkdown_TreeSitterMarkdownInline"
    case .json: return "TreeSitterJSON_TreeSitterJSON"
    case .typescript: return "TreeSitterTypeScript_TreeSitterTypeScript"
    case .javascript: return "TreeSitterJavaScript_TreeSitterJavaScript"
    case .tsx: return "TreeSitterTypeScript_TreeSitterTSX"
    case .css: return "TreeSitterCSS_TreeSitterCSS"
    case .html: return "TreeSitterHTML_TreeSitterHTML"
    case .python: return "TreeSitterPython_TreeSitterPython"
    case .go: return "TreeSitterGo_TreeSitterGo"
    case .rust: return "TreeSitterRust_TreeSitterRust"
    case .yaml: return "TreeSitterYAML_TreeSitterYAML"
    case .toml: return "TreeSitterTOML_TreeSitterTOML"
    case .bash: return "TreeSitterBash_TreeSitterBash"
    case .dockerfile: return "TreeSitterDockerfile_TreeSitterDockerfile"
    }
  }

  struct QueryFile: Hashable {
    let bundle: String
    let path: String

    init(grammar: Grammar, name: String) {
      bundle = grammar.bundleName
      path = name
    }

    init(orbe path: String) {
      bundle = LanguageRegistry.orbeBundleName
      self.path = path
    }
  }

  var highlightFiles: [QueryFile] {
    switch self {
    case .javascript:
      return [
        QueryFile(grammar: .javascript, name: "highlights.scm"),
        QueryFile(grammar: .javascript, name: "highlights-jsx.scm"),
        QueryFile(grammar: .javascript, name: "highlights-params.scm"),
      ]
    case .typescript:
      return [
        QueryFile(grammar: .typescript, name: "highlights.scm"),
        QueryFile(grammar: .javascript, name: "highlights.scm"),
      ]
    case .tsx:
      return [
        QueryFile(grammar: .tsx, name: "highlights.scm"),
        QueryFile(grammar: .javascript, name: "highlights-jsx.scm"),
        QueryFile(grammar: .javascript, name: "highlights.scm"),
      ]
    default:
      return [QueryFile(grammar: self, name: "highlights.scm")]
    }
  }

  var injectionFile: QueryFile? {
    switch self {
    case .typescript, .tsx, .javascript:
      return QueryFile(grammar: .javascript, name: "injections.scm")
    case .markdownInline:
      return QueryFile(orbe: "markdown_inline/injections.scm")
    case .markdown, .html, .rust, .swift:
      return QueryFile(grammar: self, name: "injections.scm")
    case .json, .css, .python, .go, .yaml, .toml, .bash, .dockerfile: return nil
    }
  }
}

struct LanguagePointer: @unchecked Sendable {
  let raw: OpaquePointer

  init(_ raw: OpaquePointer) {
    self.raw = raw
  }
}
