import Foundation
import os

/// 文法ごとの色付けの規則（`GrammarRules`: 文法と highlights・injections の問い合わせ）を、注入された queries の根から
/// 組む。根は `.app` なら `Contents/Resources`、`swift build` なら `.build/<config>` で、そこに SwiftPM の資源バンドル
/// `<bundleName>.bundle` が並ぶ。queries は文法のパッケージのバンドル、上流の代わりに Orbe が持つものは Orbe のバンドル
/// （`orbeBundleName`）にある。根が nil・バンドル不在・queries が読めないときは nil＝色無しで、失敗として扱わない。結果は
/// キャッシュする。複数の文書の構文の裏の仕事から同時に引かれるので、キャッシュは lock で守る（初めて使う文法はその場で
/// 組む）。
public final class LanguageRegistry: Sendable {
  /// 単発ハイライトの既定バイト上限（64KB 超は構文彩色を省略する）。
  public static let defaultHighlightMaxBytes = 64 * 1024

  private let queriesRoot: URL?
  private let cache = OSAllocatedUnfairLock(initialState: [Grammar: GrammarRules?]())
  private let highlightQueue = DispatchSerialQueue(
    label: "dev.orbe.editor.syntax.oneshot", qos: .userInitiated)

  /// Orbe 自身の資源バンドルの名前（SwiftPM の `<パッケージ名>_<ターゲット名>`）。
  static let orbeBundleName = "Orbe_OrbeEditorCore"

  public init(queriesRoot: URL?) {
    self.queriesRoot = queriesRoot
  }

  /// コード文字列と fenced code の情報文字列から、専用直列キュー上で非同期に構文彩色区間を求める。
  /// タスクキャンセル時は内部 `SyntaxCancellation` を通じて tree-sitter C 層の解析も中断する。
  public func highlight(
    code: String, language infoString: String, maxBytes: Int = defaultHighlightMaxBytes
  ) async -> [HighlightSpan] {
    guard !code.isEmpty, code.utf8.count <= maxBytes,
      let token = Self.languageToken(from: infoString),
      let grammar = Grammar(injectionName: token)
    else { return [] }
    if Task.isCancelled { return [] }
    let cancellation = SyntaxCancellation()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        highlightQueue.async {
          guard !cancellation.isCancelled,
            let rules = self.rules(for: grammar)
          else {
            continuation.resume(returning: [])
            return
          }
          let spans = Self.runHighlight(
            code: code, rules: rules, registry: self, cancellation: cancellation)
          continuation.resume(returning: spans)
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  /// 静止プレビュー・テスト専用の同期ハイライト。
  public func highlightSync(
    code: String, language infoString: String, maxBytes: Int = defaultHighlightMaxBytes
  ) -> [HighlightSpan] {
    guard !code.isEmpty, code.utf8.count <= maxBytes,
      let token = Self.languageToken(from: infoString),
      let grammar = Grammar(injectionName: token),
      let rules = rules(for: grammar)
    else { return [] }
    return Self.runHighlight(
      code: code, rules: rules, registry: self, cancellation: SyntaxCancellation())
  }

  private static func languageToken(from infoString: String) -> String? {
    infoString.split(whereSeparator: \.isWhitespace).first.map(String.init)
  }

  private static func runHighlight(
    code: String, rules: GrammarRules, registry: LanguageRegistry,
    cancellation: SyntaxCancellation
  ) -> [HighlightSpan] {
    let rope = TextRope(code)
    let layers = SyntaxLayers(rules: rules, registry: registry, cancellation: cancellation)
    layers.parseAll(rope)
    guard !layers.isCancelled else { return [] }
    let spans = layers.roles(in: NSRange(location: 0, length: rope.length))
    return layers.isCancelled ? [] : spans
  }

  func rules(for language: SyntaxLanguage) -> GrammarRules? {
    rules(for: language.grammar)
  }

  /// injections が名乗る言語名（と fenced code の慣用名）から規則を引く。知らない名前は nil。
  func rules(forInjection name: String) -> GrammarRules? {
    Grammar(injectionName: name).flatMap { rules(for: $0) }
  }

  /// 組むのは lock の外——初めての文法を組む間、他の文書（main を含む）が別の文法を引くのを待たせない。同じ文法を同時に
  /// 組んだときは先に入れた方を使う。
  func rules(for grammar: Grammar) -> GrammarRules? {
    if let cached = cache.withLock({ $0[grammar] }) { return cached }
    let rules = load(grammar)
    return cache.withLock { cache in
      if let cached = cache[grammar] { return cached }
      cache[grammar] = rules
      return rules
    }
  }

  private func load(_ grammar: Grammar) -> GrammarRules? {
    guard let highlights = query(grammar.highlightFiles, for: grammar) else { return nil }
    let injections = grammar.injectionFile.flatMap { query([$0], for: grammar) }
    return GrammarRules(grammar: grammar, highlights: highlights, injections: injections)
  }

  /// 複数ファイルを連結して 1 つの問い合わせに組む。どれか 1 つでも無ければ nil。
  private func query(_ files: [Grammar.QueryFile], for grammar: Grammar) -> SyntaxQuery? {
    var source = Data()
    for file in files {
      guard let url = url(of: file), let data = try? Data(contentsOf: url) else { return nil }
      source.append(data)
      source.append(0x0A)
    }
    return SyntaxQuery(language: grammar.language, source: source)
  }

  /// バンドル内の queries の所在。SwiftPM は `<bundle>/queries`、Xcode は `Contents/Resources/queries`。
  private func url(of file: Grammar.QueryFile) -> URL? {
    guard let root = queriesRoot else { return nil }
    let bundle = root.appendingPathComponent("\(file.bundle).bundle", isDirectory: true)
    for dir in ["queries", "Contents/Resources/queries"] {
      let url = bundle.appendingPathComponent(dir, isDirectory: true).appendingPathComponent(
        file.path)
      if FileManager.default.isReadableFile(atPath: url.path) { return url }
    }
    return nil
  }
}
