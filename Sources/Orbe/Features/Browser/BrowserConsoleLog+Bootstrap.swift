import Foundation
import WebKit

/// `BrowserConsoleLog` がメインフレームへ注入する Console / Network 収集用 `WKUserScript`。
extension BrowserConsoleLog {
  func makeBootstrapScript() -> WKUserScript {
    WKUserScript(
      source: Self.makeBootstrapSource(bridgeToken: bridgeToken),
      injectionTime: .atDocumentStart,
      forMainFrameOnly: true, in: .page)
  }

  private static let bootstrapFormatterConfig = FormatterConfig(
    fnName: "fmt", errFnName: "fmtErr", tagFnName: "safeTag", tagStrFnName: "safeTagStr",
    quoteTopLevelStrings: false, skipAccessors: true,
    maxStringLength: BrowserConsoleLog.maxMessageLength * 2,
    maxDepth: 2, maxItems: 20, maxKeys: 20)

  private static let bootstrapFormatter = makeFormatterSource(bootstrapFormatterConfig)

  private static func makeBootstrapSource(bridgeToken: String) -> String {
    let tagStr = bootstrapFormatterConfig.tagStrFnName
    let maxMsg = Self.maxMessageLength * 2
    let maxSrc = Self.maxSourceLength * 2
    return [
      "(() => {",
      "  \"use strict\";",
      bootstrapNativeBindings(bridgeToken: bridgeToken),
      bootstrapMessagingHelpers(maxSrc: maxSrc),
      bootstrapFormatter,
      bootstrapLifecycleHooks(),
      bootstrapConsoleHooks(maxMsg: maxMsg),
      bootstrapConsoleErrorListeners(tagStr: tagStr, maxMsg: maxMsg, maxSrc: maxSrc),
      bootstrapFetchHook(tagStr: tagStr, maxSrc: maxSrc),
      bootstrapXHRHook(tagStr: tagStr, maxSrc: maxSrc),
      "})();",
    ].joined(separator: "\n")
  }

  private static func bootstrapNativeBindings(bridgeToken: String) -> String {
    """
      if (window.__orbeConsoleInstalled) return;
      Object.defineProperty(window, "__orbeConsoleInstalled", { value: true, configurable: false });
      const bridgeToken = "\(bridgeToken)";
      const _now = Date.now.bind(Date);
      const _rand = Math.random.bind(Math);
      const _perfNow = (typeof performance !== "undefined" && typeof performance.now === "function")
        ? performance.now.bind(performance) : _now;
      const _addEventListener = EventTarget.prototype.addEventListener;
      const _fnApply = Function.prototype.apply;
      const _WeakMap = WeakMap;
      const _WeakSet = WeakSet;
      const _wmGet = WeakMap.prototype.get;
      const _wmSet = WeakMap.prototype.set;
      const _wmDelete = WeakMap.prototype.delete;
      const _wsHas = WeakSet.prototype.has;
      const _wsAdd = WeakSet.prototype.add;
      const _Promise = Promise;
      const _promiseThen = Promise.prototype.then;
      const _handler = window.webkit && window.webkit.messageHandlers
        && window.webkit.messageHandlers["\(BrowserConsoleLog.messageHandlerName)"];
      const _postMessage = _handler && typeof _handler.postMessage === "function"
        ? _handler.postMessage.bind(_handler) : null;
      const _docVisGet = typeof Document !== "undefined"
        ? Object.getOwnPropertyDescriptor(Document.prototype, "visibilityState")?.get : null;
      const _evTargetGet = typeof Event !== "undefined"
        ? Object.getOwnPropertyDescriptor(Event.prototype, "target")?.get : null;
      const _evPersistedGet = typeof PageTransitionEvent !== "undefined"
        ? Object.getOwnPropertyDescriptor(PageTransitionEvent.prototype, "persisted")?.get : null;
      const _xhrReadyStateGet = typeof XMLHttpRequest !== "undefined"
        ? Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "readyState")?.get : null;
      const _xhrStatusGet = typeof XMLHttpRequest !== "undefined"
        ? Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "status")?.get : null;
      const _xhrStatusTextGet = typeof XMLHttpRequest !== "undefined"
        ? Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "statusText")?.get : null;
    """
  }

  private static func bootstrapMessagingHelpers(maxSrc: Int) -> String {
    let burst = Int(BrowserConsoleRateBucket.burstCapacity)
    let perSec = Int(BrowserConsoleRateBucket.refillPerSecond)
    return """
        let docSeq = 0;
        const makeDocId = () => `${++docSeq}-${_now()}-${_rand().toString(36).slice(2, 10)}`;
        let docId = makeDocId();
        const capStr = (s, limit) => {
          if (typeof s !== "string") return "";
          return s.length > limit ? s.slice(0, limit) : s;
        };
        const RATE_BURST = \(burst);
        const RATE_PER_MS = \(perSec) / 1000;
        const readClock = () => {
          try { return _perfNow(); } catch (_) { return _now(); }
        };
        const makeBucket = () => ({ tokens: RATE_BURST, last: readClock() });
        const consoleBucket = makeBucket();
        const networkBucket = makeBucket();
        const takeToken = (bucket) => {
          const t = readClock();
          const dt = t - bucket.last;
          if (dt > 0) {
            bucket.tokens = Math.min(RATE_BURST, bucket.tokens + dt * RATE_PER_MS);
            bucket.last = t;
          } else if (dt < 0) {
            bucket.last = t;
          }
          if (bucket.tokens < 1) return false;
          bucket.tokens -= 1;
          return true;
        };
        const post = (payload) => {
          try {
            if (_postMessage) _postMessage(payload);
          } catch (_) {}
        };
        const postNetwork = (payload) => {
          if (takeToken(networkBucket)) post(payload);
        };
        const currentHref = () => {
          try {
            return typeof location !== "undefined" ? capStr(String(location.href || ""), \(maxSrc)) : "";
          } catch (_) {
            return "";
          }
        };
        const postDocumentStart = () => {
          post({ kind: "documentStart", token: bridgeToken, docId, url: currentHref() });
        };
        const postBFCacheRestore = () => {
          post({ kind: "bfcacheRestore", token: bridgeToken, docId, url: currentHref() });
        };
      """
  }

  private static func bootstrapLifecycleHooks() -> String {
    """
      postDocumentStart();
      let bfcacheState = 0; // 0: idle, 1: persisted-hidden, 2: rotated-at-visibility
      const readPersisted = (ev) => {
        try {
          if (!ev) return false;
          return _evPersistedGet ? Boolean(_evPersistedGet.call(ev)) : Boolean(ev.persisted);
        } catch (_) {
          return false;
        }
      };
      const readTarget = (ev) => {
        try {
          if (!ev) return null;
          return _evTargetGet ? _evTargetGet.call(ev) : ev.target;
        } catch (_) {
          return null;
        }
      };
      const readVisState = () => {
        try {
          return _docVisGet ? _docVisGet.call(document) : document.visibilityState;
        } catch (_) {
          return "";
        }
      };
      _addEventListener.call(window, "pagehide", (ev) => {
        if (!ev || ev.isTrusted !== true) return;
        if (readPersisted(ev)) bfcacheState = 1;
      }, true);
      _addEventListener.call(window, "visibilitychange", (ev) => {
        if (!ev || ev.isTrusted !== true) return;
        if (readTarget(ev) !== document) return;
        if (bfcacheState === 1 && readVisState() === "visible") {
          bfcacheState = 2;
          docId = makeDocId();
          postBFCacheRestore();
        }
      }, true);
      _addEventListener.call(window, "pageshow", (ev) => {
        if (!ev || ev.isTrusted !== true) return;
        if (!readPersisted(ev)) return;
        if (bfcacheState === 2) {
          bfcacheState = 0;
          return;
        }
        bfcacheState = 0;
        docId = makeDocId();
        postBFCacheRestore();
      }, true);
    """
  }

  private static func bootstrapConsoleHooks(maxMsg: Int) -> String {
    """
      const MAX_CONSOLE_ARGS = 64;
      let inConsoleHook = false;
      for (const level of ["log", "info", "debug", "warn", "error"]) {
        const orig = console[level];
        if (typeof orig !== "function") continue;
        console[level] = function (...args) {
          if (!inConsoleHook) {
            inConsoleHook = true;
            try {
              if (takeToken(consoleBucket)) {
                const parts = [];
                const cap = Math.min(args.length, MAX_CONSOLE_ARGS);
                let totalLen = 0;
                for (let i = 0; i < cap; i++) {
                  const part = fmt(args[i]);
                  parts.push(part);
                  totalLen += part.length + 1;
                  if (totalLen >= \(maxMsg)) break;
                }
                if (args.length > MAX_CONSOLE_ARGS && totalLen < \(maxMsg)) parts.push("…");
                post({
                  kind: "console", token: bridgeToken, docId, level,
                  message: capStr(parts.join(" "), \(maxMsg)),
                  source: ""
                });
              }
            } catch (_) {
            } finally {
              inConsoleHook = false;
            }
          }
          return _fnApply.call(orig, this, args);
        };
      }
    """
  }

  private static func bootstrapConsoleErrorListeners(
    tagStr: String, maxMsg: Int, maxSrc: Int
  ) -> String {
    """
      _addEventListener.call(window, "error", (ev) => {
        try {
          if (!takeToken(consoleBucket)) return;
          const err = ev && ev.error;
          const msg = err ? fmtErr(err) : ((ev && ev.message) || "Uncaught error");
          const src = ev && ev.filename ? `${ev.filename}:${ev.lineno || 0}:${ev.colno || 0}` : "";
          post({
            kind: "console", token: bridgeToken, docId, level: "error",
            message: capStr(\(tagStr)(msg), \(maxMsg)),
            source: capStr(src, \(maxSrc))
          });
        } catch (_) {}
      });

      _addEventListener.call(window, "unhandledrejection", (ev) => {
        try {
          if (!takeToken(consoleBucket)) return;
          const reason = ev ? ev.reason : undefined;
          const msg = `Unhandled Promise Rejection: ${fmt(reason)}`;
          post({
            kind: "console", token: bridgeToken, docId, level: "error",
            message: capStr(msg, \(maxMsg)),
            source: ""
          });
        } catch (_) {}
      });
    """
  }
}
