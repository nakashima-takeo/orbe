import Foundation
import WebKit

/// `BrowserConsoleLog` が注入する `WKUserScript`・CSP 非依存の評価 IIFE・エラー整形。
extension BrowserConsoleLog {
  static func makeBootstrapScript() -> WKUserScript {
    WKUserScript(
      source: bootstrapSource, injectionTime: .atDocumentStart,
      forMainFrameOnly: true, in: .page)
  }

  /// グローバルを汚さず `eval()` を使わないインライン式評価・整形 IIFE を組み立てる。
  static func wrappedEvalScript(for code: String) -> String {
    """
    (() => {
    \(evalFormattersSource)
      try {
        const __v = (
    \(code)
        );
        return { ok: true, text: __fmt(__v) };
      } catch (e) {
        return {
          ok: false,
          text: __fmtErr(e)
        };
      }
    })()
    """
  }

  private static let jsErrorFormatterBody = """
        if (!e || typeof e !== "object") return String(e);
        const name = e.name ? String(e.name) : "Error";
        const msg = e.message ? String(e.message) : "";
        const head = msg ? `${name}: ${msg}` : name;
        const stack = typeof e.stack === "string" ? e.stack.trim() : "";
        if (!stack) return head;
        return stack.startsWith(head) || (msg && stack.includes(msg)) ? stack : `${head}\\n${stack}`;
    """

  private static let evalFormattersSource = """
      const __fmtErr = (e) => {
    \(jsErrorFormatterBody)
      };
      const __fmt = (v, d = 0, seen = new WeakSet()) => {
        if (v === undefined) return "undefined";
        if (v === null) return "null";
        const t = typeof v;
        if (t === "string") return d === 0 ? JSON.stringify(v) : JSON.stringify(v);
        if (t === "number" || t === "boolean" || t === "symbol" || t === "bigint") return String(v);
        if (t === "function") return `[Function${v.name ? ": " + v.name : ""}]`;
        if (v instanceof Error) return __fmtErr(v);
        if (typeof Element !== "undefined" && v instanceof Element) {
          const id = v.id ? "#" + v.id : "";
          const cls = typeof v.className === "string" && v.className.trim()
            ? "." + v.className.trim().split(/\\s+/).slice(0, 3).join(".") : "";
          return `<${v.tagName.toLowerCase()}${id}${cls}>`;
        }
        if (typeof Node !== "undefined" && v instanceof Node) return `[${v.nodeName}]`;
        if (d >= 3) return Array.isArray(v) ? `[Array(${v.length})]` : "{…}";
        if (seen.has(v)) return "[Circular]";
        seen.add(v);
        if (v instanceof Map) {
          const items = Array.from(v.entries()).slice(0, 20)
            .map(([k, val]) => `${__fmt(k, d + 1, seen)} => ${__fmt(val, d + 1, seen)}`);
          return `Map(${v.size}) { ${items.join(", ")} }`;
        }
        if (v instanceof Set) {
          const items = Array.from(v.values()).slice(0, 20)
            .map((val) => __fmt(val, d + 1, seen));
          return `Set(${v.size}) { ${items.join(", ")} }`;
        }
        if (Array.isArray(v)) {
          const items = v.slice(0, 30).map((item) => __fmt(item, d + 1, seen));
          if (v.length > 30) items.push(`… +${v.length - 30}`);
          return `[${items.join(", ")}]`;
        }
        const keys = Object.keys(v).slice(0, 25);
        const pairs = keys.map((k) => `${k}: ${__fmt(v[k], d + 1, seen)}`);
        if (Object.keys(v).length > 25) pairs.push("…");
        return `{ ${pairs.join(", ")} }`;
      };
    """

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

  private static let bootstrapSource = """
    (() => {
      if (window.__orbeConsoleInstalled) return;
      Object.defineProperty(window, "__orbeConsoleInstalled", { value: true, configurable: false });
      const docId = `${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
      const post = (payload) => {
        try {
          const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.orbeConsole;
          if (h) h.postMessage(payload);
        } catch (_) {}
      };
      const fmtErr = (e) => {
    \(jsErrorFormatterBody)
      };
      const fmt = (v, d = 0, seen = new WeakSet()) => {
        if (v === undefined) return "undefined";
        if (v === null) return "null";
        const t = typeof v;
        if (t === "string") return d === 0 ? v : JSON.stringify(v);
        if (t === "number" || t === "boolean" || t === "symbol" || t === "bigint") return String(v);
        if (t === "function") return `[Function${v.name ? ": " + v.name : ""}]`;
        if (v instanceof Error) return fmtErr(v);
        if (typeof Element !== "undefined" && v instanceof Element) {
          const id = v.id ? "#" + v.id : "";
          const cls = typeof v.className === "string" && v.className.trim()
            ? "." + v.className.trim().split(/\\s+/).slice(0, 3).join(".") : "";
          return `<${v.tagName.toLowerCase()}${id}${cls}>`;
        }
        if (d >= 2) return Array.isArray(v) ? `[Array(${v.length})]` : "{…}";
        if (seen.has(v)) return "[Circular]";
        seen.add(v);
        if (Array.isArray(v)) {
          return `[${v.slice(0, 20).map((x) => fmt(x, d + 1, seen)).join(", ")}]`;
        }
        try {
          const keys = Object.keys(v).slice(0, 20);
          return `{ ${keys.map((k) => `${k}: ${fmt(v[k], d + 1, seen)}`).join(", ")} }`;
        } catch (_) {
          return String(v);
        }
      };

      post({
        kind: "documentStart",
        docId,
        url: typeof location !== "undefined" ? String(location.href || "") : ""
      });

      for (const level of ["log", "info", "debug", "warn", "error"]) {
        const orig = console[level];
        if (typeof orig !== "function") continue;
        console[level] = function (...args) {
          try {
            const msg = args.map((a) => fmt(a)).join(" ");
            post({ kind: "console", docId, level, message: msg, source: "" });
          } catch (_) {}
          return orig.apply(this, args);
        };
      }

      window.addEventListener("error", (ev) => {
        const err = ev && ev.error;
        const msg = err ? fmtErr(err) : ((ev && ev.message) || "Uncaught error");
        const src = ev && ev.filename ? `${ev.filename}:${ev.lineno || 0}:${ev.colno || 0}` : "";
        post({ kind: "console", docId, level: "error", message: String(msg), source: src });
      });

      window.addEventListener("unhandledrejection", (ev) => {
        const reason = ev ? ev.reason : undefined;
        const msg = `Unhandled Promise Rejection: ${fmt(reason)}`;
        post({ kind: "console", docId, level: "error", message: msg, source: "" });
      });

      if (typeof window.fetch === "function") {
        const origFetch = window.fetch.bind(window);
        window.fetch = function (input, init) {
          const started = performance.now();
          const reqUrl = typeof input === "string" ? input : (input && input.url) || String(input);
          const method = ((init && init.method) || (input && input.method) || "GET").toUpperCase();
          return origFetch(input, init).then(
            (res) => {
              const durationMs = Math.round(performance.now() - started);
              post({
                kind: "network", docId, transport: "fetch", method, url: reqUrl,
                status: res.status || 0, statusText: res.statusText || "",
                durationMs, aborted: false
              });
              return res;
            },
            (err) => {
              const durationMs = Math.round(performance.now() - started);
              const isAbort = Boolean(
                (err && err.name === "AbortError")
                || (init && init.signal && init.signal.aborted)
              );
              post({
                kind: "network", docId, transport: "fetch", method, url: reqUrl,
                status: 0,
                statusText: isAbort ? "aborted" : String((err && err.message) || err || "Network error"),
                durationMs, aborted: isAbort
              });
              throw err;
            }
          );
        };
      }

      if (typeof XMLHttpRequest !== "undefined") {
        const meta = new WeakMap();
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          meta.set(this, { method: String(method || "GET").toUpperCase(), url: String(url || "") });
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          const info = meta.get(this) || { method: "GET", url: "" };
          const started = performance.now();
          let reported = false;
          const report = (status, statusText, aborted) => {
            if (reported) return;
            reported = true;
            const durationMs = Math.round(performance.now() - started);
            post({
              kind: "network", docId, transport: "xhr", method: info.method, url: info.url,
              status, statusText, durationMs, aborted
            });
          };
          this.addEventListener("load", () => report(this.status || 0, this.statusText || "", false));
          this.addEventListener("error", () => report(0, "Network error", false));
          this.addEventListener("timeout", () => report(0, "Timeout", false));
          this.addEventListener("abort", () => report(0, "aborted", true));
          return origSend.apply(this, arguments);
        };
      }
    })();
    """
}
