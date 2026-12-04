import Foundation
import WebKit

/// `BrowserConsoleLog` の CSP 非依存評価 IIFE・共通値フォーマッタ・オリジン正規化・エラー整形。
extension BrowserConsoleLog {
  struct FormatterConfig {
    let fnName: String
    let errFnName: String
    let tagFnName: String
    let tagStrFnName: String
    let quoteTopLevelStrings: Bool
    let skipAccessors: Bool
    let maxStringLength: Int
    let maxDepth: Int
    let maxItems: Int
    let maxKeys: Int
  }

  /// グローバルを汚さず `eval()` を使わないインライン式評価・整形 IIFE を組み立てる。
  /// 式評価と値整形の `try/catch` を分離し、例外を投げる getter 等で評価成功が `.evalError` に化けるのを防ぐ。
  static func wrappedEvalScript(for code: String) -> String {
    let maxText = Self.maxMessageLength * 2
    let formatters = makeFormatterSource(
      FormatterConfig(
        fnName: "__fmt", errFnName: "__fmtErr", tagFnName: "__safeTag",
        tagStrFnName: "__safeTagStr", quoteTopLevelStrings: true,
        skipAccessors: false, maxStringLength: maxText,
        maxDepth: 3, maxItems: 30, maxKeys: 25))
    return """
      (() => {
      \(formatters)
        const __cap = (s) => (typeof s === "string" && s.length > \(maxText) ? s.slice(0, \(maxText)) : s);
        let __v;
        try {
          __v = (
      \(code)
          );
        } catch (e) {
          return { ok: false, text: __cap(__fmtErr(e)) };
        }
        try {
          return { ok: true, text: __cap(__fmt(__v)) };
        } catch (_) {
          return { ok: true, text: __cap(__safeTag(__v)) };
        }
      })()
      """
  }

  static func stripTrailingSemicolons(_ code: String) -> String {
    var trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
    while trimmed.hasSuffix(";") {
      trimmed = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return trimmed
  }

  @MainActor
  static func normalizedOrigin(from origin: WKSecurityOrigin) -> OriginKey? {
    let scheme = origin.protocol.lowercased()
    guard scheme == "http" || scheme == "https" else { return nil }
    let rawHost = origin.host
    guard !rawHost.isEmpty,
      !BrowserURLInput.normalizeDomain(rawHost).isEmpty,
      let port = BrowserTabRuntime.effectivePort(scheme: scheme, port: origin.port)
    else { return nil }
    return OriginKey(
      scheme: scheme, host: BrowserTabRuntime.normalizedOriginHost(rawHost), port: port)
  }

  static func normalizedOrigin(from url: URL?) -> OriginKey? {
    guard let url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      let scheme = url.scheme?.lowercased(),
      let rawHost = url.host,
      let port = BrowserTabRuntime.effectivePort(scheme: scheme, port: url.port)
    else { return nil }
    return OriginKey(
      scheme: scheme, host: BrowserTabRuntime.normalizedOriginHost(rawHost), port: port)
  }

  static func makeFormatterSource(_ config: FormatterConfig) -> String {
    makeErrorFormatterSource(config) + "\n" + makeValueFormatterSource(config)
  }

  private static func makeErrorFormatterSource(_ c: FormatterConfig) -> String {
    """
      const \(c.tagFnName) = (v) => {
        try { return Object.prototype.toString.call(v); } catch (_) { return "[Unformattable]"; }
      };
      const \(c.tagStrFnName) = (v) => {
        try { return String(v); } catch (_) { return \(c.tagFnName)(v); }
      };
      const \(c.errFnName) = (e) => {
        try {
          if (!e || typeof e !== "object") return \(c.tagStrFnName)(e);
          let name = "Error";
          let msg = "";
          let stack = "";
          try { if (e.name) name = \(c.tagStrFnName)(e.name); } catch (_) {}
          try { if (e.message) msg = \(c.tagStrFnName)(e.message); } catch (_) {}
          try { if (typeof e.stack === "string") stack = e.stack.trim(); } catch (_) {}
          const head = msg ? `${name}: ${msg}` : name;
          if (!stack) return head;
          return stack.startsWith(head) || (msg && stack.includes(msg)) ? stack : `${head}\\n${stack}`;
        } catch (_) {
          return \(c.tagFnName)(e);
        }
      };
    """
  }

  private static func makePropertyHelperSource(_ c: FormatterConfig, hasOwnFn: String) -> String {
    guard c.skipAccessors else {
      return "  const \(hasOwnFn) = Object.prototype.hasOwnProperty;"
    }
    let getDescFn = "\(c.fnName)GetDesc"
    let propFn = "\(c.fnName)Prop"
    return """
        const \(hasOwnFn) = Object.prototype.hasOwnProperty;
        const \(getDescFn) = Object.getOwnPropertyDescriptor;
        const \(propFn) = (obj, k, d, seen) => {
          try {
            const desc = \(getDescFn)(obj, k);
            if (desc && (typeof desc.get === "function" || typeof desc.set === "function")) {
              if (typeof desc.get === "function" && typeof desc.set === "function") return "[Getter/Setter]";
              return typeof desc.get === "function" ? "[Getter]" : "[Setter]";
            }
            if (desc && "value" in desc) return \(c.fnName)(desc.value, d + 1, seen);
            return desc ? "[Unreadable]" : "undefined";
          } catch (_) {
            return "[Unreadable]";
          }
        };
      """
  }

  private static func makeValueFormatterSource(_ c: FormatterConfig) -> String {
    let capArg = "v.length > \(c.maxStringLength) ? v.slice(0, \(c.maxStringLength)) : v"
    let stringBranch =
      c.quoteTopLevelStrings
      ? "if (t === \"string\") return JSON.stringify(\(capArg));"
      : "if (t === \"string\") return d === 0 ? (\(capArg)) : JSON.stringify(\(capArg));"
    let hasOwnFn = "\(c.fnName)HasOwn"
    let propHelper = makePropertyHelperSource(c, hasOwnFn: hasOwnFn)
    let collectionBody = makeCollectionFormatterBody(c, hasOwnFn: hasOwnFn)
    return """
      \(propHelper)
        const \(c.fnName) = (v, d = 0, seen = new WeakSet()) => {
          try {
            if (v === undefined) return "undefined";
            if (v === null) return "null";
            const t = typeof v;
            \(stringBranch)
            if (t === "number" || t === "boolean" || t === "symbol" || t === "bigint") return String(v);
            if (t === "function") {
              let fn = "";
              try { fn = v.name ? ": " + String(v.name) : ""; } catch (_) {}
              return `[Function${fn}]`;
            }
            if (v instanceof Error) return \(c.errFnName)(v);
            if (typeof Element !== "undefined" && v instanceof Element) {
              let tag = "element"; let id = ""; let cls = "";
              try { tag = String(v.tagName || "element").toLowerCase(); } catch (_) {}
              try { id = v.id ? "#" + String(v.id) : ""; } catch (_) {}
              try {
                if (typeof v.className === "string" && v.className.trim()) {
                  cls = "." + v.className.trim().split(/\\s+/).slice(0, 3).join(".");
                }
              } catch (_) {}
              return `<${tag}${id}${cls}>`;
            }
            if (typeof Node !== "undefined" && v instanceof Node) {
              try { return `[${String(v.nodeName)}]`; } catch (_) { return \(c.tagFnName)(v); }
            }
            if (d >= \(c.maxDepth)) return Array.isArray(v) ? `[Array(${v.length})]` : "{…}";
            if (seen.has(v)) return "[Circular]";
            seen.add(v);
            try {
      \(collectionBody)
            } finally {
              seen.delete(v);
            }
          } catch (_) {
            return \(c.tagFnName)(v);
          }
        };
      """
  }

  private static func makeCollectionFormatterBody(
    _ c: FormatterConfig, hasOwnFn: String
  ) -> String {
    let arrayElemExpr =
      c.skipAccessors
      ? "\(hasOwnFn).call(v, i) ? \(c.fnName)Prop(v, i, d, seen) : \"undefined\""
      : "\(c.fnName)(v[i], d + 1, seen)"
    let objectPropStmt =
      c.skipAccessors
      ? "const formatted = \(c.fnName)Prop(v, k, d, seen);"
      : "let formatted; try { formatted = \(c.fnName)(v[k], d + 1, seen); } catch (_) { formatted = \"[Unreadable]\"; }"
    return """
              if (v instanceof Map) {
                const items = [];
                for (const entry of v) {
                  if (items.length >= \(c.maxItems)) break;
                  items.push(`${\(c.fnName)(entry[0], d + 1, seen)} => ${\(c.fnName)(entry[1], d + 1, seen)}`);
                }
                if (v.size > \(c.maxItems)) items.push(`… +${v.size - \(c.maxItems)}`);
                return `Map(${v.size}) { ${items.join(", ")} }`;
              }
              if (v instanceof Set) {
                const items = [];
                for (const val of v) {
                  if (items.length >= \(c.maxItems)) break;
                  items.push(\(c.fnName)(val, d + 1, seen));
                }
                if (v.size > \(c.maxItems)) items.push(`… +${v.size - \(c.maxItems)}`);
                return `Set(${v.size}) { ${items.join(", ")} }`;
              }
              if (ArrayBuffer.isView(v)) {
                if (v instanceof DataView) return `DataView(${v.byteLength})`;
                const ctor = (v.constructor && v.constructor.name) || "TypedArray";
                const len = typeof v.length === "number" ? v.length : v.byteLength;
                const cap = Math.min(len, \(c.maxItems));
                const items = [];
                for (let i = 0; i < cap; i++) items.push(String(v[i]));
                if (len > \(c.maxItems)) items.push(`… +${len - \(c.maxItems)}`);
                return `${ctor}(${len}) [${items.join(", ")}]`;
              }
              if (Array.isArray(v)) {
                const items = [];
                const cap = Math.min(v.length, \(c.maxItems));
                for (let i = 0; i < cap; i++) items.push(\(arrayElemExpr));
                if (v.length > \(c.maxItems)) items.push(`… +${v.length - \(c.maxItems)}`);
                return `[${items.join(", ")}]`;
              }
              const pairs = [];
              let truncated = false;
              for (const k in v) {
                if (!\(hasOwnFn).call(v, k)) continue;
                if (pairs.length >= \(c.maxKeys)) {
                  truncated = true;
                  break;
                }
                \(objectPropStmt)
                pairs.push(`${k}: ${formatted}`);
              }
              if (truncated) pairs.push("…");
              return `{ ${pairs.join(", ")} }`;
      """
  }

  static func isParseSyntaxError(_ error: Error) -> Bool {
    let nsError = error as NSError
    if let jsMessage = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String {
      let lower = jsMessage.lowercased()
      if lower.contains("syntaxerror") || lower.contains("unexpected")
        || lower.contains("cannot parse") || lower.contains("expected ')'")
      {
        return true
      }
    }
    let desc = nsError.localizedDescription.lowercased()
    return desc.contains("syntaxerror") || desc.contains("unexpected")
  }

  static func isUnsupportedResultTypeError(_ error: Error) -> Bool {
    let nsError = error as NSError
    return nsError.domain == WKError.errorDomain
      && nsError.code == WKError.Code.javaScriptResultTypeIsUnsupported.rawValue
  }

  static func normalizedDocumentURL(_ url: URL) -> URL? {
    guard BrowserURLInput.isValidHTTPNavigationURL(url) else { return nil }
    return BrowserTabRuntime.normalizedURLWithoutFragment(url)
  }

  static func formatEvalError(_ error: Error) -> String {
    let nsError = error as NSError
    if let jsMessage = nsError.userInfo["WKJavaScriptExceptionMessage"] as? String,
      !jsMessage.isEmpty
    {
      return jsMessage
    }
    return error.localizedDescription
  }

  static func formatNativeResult(_ value: Any?) -> String {
    guard let raw = value, let unwrapped = unwrapOptional(raw) else { return "undefined" }
    if unwrapped is Void { return "undefined" }
    if unwrapped is NSNull { return "null" }
    if let str = unwrapped as? String { return "\"\(str)\"" }
    if let num = unwrapped as? NSNumber {
      if CFGetTypeID(num) == CFBooleanGetTypeID() {
        return num.boolValue ? "true" : "false"
      }
      return num.stringValue
    }
    if JSONSerialization.isValidJSONObject(unwrapped),
      let data = try? JSONSerialization.data(withJSONObject: unwrapped, options: [.sortedKeys]),
      let json = String(data: data, encoding: .utf8)
    {
      return json
    }
    return String(describing: unwrapped)
  }

  private static func unwrapOptional(_ value: Any) -> Any? {
    let mirror = Mirror(reflecting: value)
    guard mirror.displayStyle == .optional else { return value }
    guard let child = mirror.children.first else { return nil }
    return unwrapOptional(child.value)
  }

  /// 巨大文字列へ `.utf8.count` や `.lowercased()` を走らせる前に O(1) 長さ見積りで即座に弾く。
  static func fitsWithinUTF8Bytes(_ raw: String, limit: Int) -> Bool {
    let fastCount = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    guard fastCount <= limit else { return false }
    return raw.utf8.count <= limit
  }

  static func consoleLevel(from raw: String) -> BrowserConsoleLevel {
    switch raw {
    case "error": .error
    case "warn": .warn
    case "info": .info
    case "debug": .debug
    default: .log
    }
  }

  static func networkFailureMessage(_ entry: BrowserNetworkEntry) -> String {
    if entry.status == 0 {
      let detail = entry.statusText.isEmpty ? "Network error" : entry.statusText
      return "\(entry.method) \(entry.url) — \(detail)"
    }
    let suffix = entry.statusText.isEmpty ? "" : " (\(entry.statusText))"
    return "\(entry.method) \(entry.url) \(entry.status)\(suffix)"
  }

  static func boundedURL(from value: Any?) -> URL? {
    guard let raw = value as? String,
      !raw.isEmpty,
      fitsWithinUTF8Bytes(raw, limit: maxURLUTF8Bytes)
    else { return nil }
    return URL(string: raw)
  }

  /// Bidi 書式文字と制御文字（改行 `\n`・タブ `\t` は維持）を除去し、文字数上限と走査上限へ収める。
  static func sanitize(_ raw: String, limit: Int) -> String {
    BrowserTextSanitizer.sanitize(raw, limit: limit, preservingNewlines: true, preservingTabs: true)
  }

  /// Bidi 書式文字・制御文字（改行 `\n`・タブ `\t` 含む）を切り詰め前に除去する単一行サニタイザ。
  static func sanitizeSingleLine(_ raw: String, limit: Int) -> String {
    BrowserTextSanitizer.sanitize(
      raw, limit: limit, preservingNewlines: false, preservingTabs: false)
  }

  /// 単一行サニタイズ後に URL 認証情報（`user:password@`）を剥離し、上限長へ収める。
  static func sanitizeURLString(_ raw: String, limit: Int) -> String {
    BrowserTextSanitizer.sanitizeURLString(raw, limit: limit)
  }

  /// Console `source` の単一行サニタイズと末尾 `:line:col` 分離後の資格情報剥離を行う。
  static func sanitizeConsoleSource(_ raw: String, limit: Int) -> String {
    BrowserTextSanitizer.sanitizeConsoleSource(raw, limit: limit)
  }
}
