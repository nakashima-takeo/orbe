import Foundation
import WebKit

/// `BrowserConsoleLog` がメインフレームへ注入する Console / Network 収集用 `WKUserScript`。
extension BrowserConsoleLog {
  func makeBootstrapScript() -> WKUserScript {
    Self.makeBootstrapScript(bfcacheToken: bfcacheToken)
  }

  static func makeBootstrapScript(bfcacheToken: String = "") -> WKUserScript {
    WKUserScript(
      source: makeBootstrapSource(bfcacheToken: bfcacheToken), injectionTime: .atDocumentStart,
      forMainFrameOnly: true, in: .page)
  }

  private static let bootstrapFormatterConfig = FormatterConfig(
    fnName: "fmt", errFnName: "fmtErr", tagFnName: "safeTag", tagStrFnName: "safeTagStr",
    quoteTopLevelStrings: false, maxDepth: 2, maxItems: 20, maxKeys: 20)

  private static let bootstrapFormatter = makeFormatterSource(bootstrapFormatterConfig)

  private static func makeBootstrapSource(bfcacheToken: String) -> String {
    let tagStr = bootstrapFormatterConfig.tagStrFnName
    let maxMsg = Self.maxMessageLength * 2
    let maxSrc = Self.maxSourceLength * 2
    return """
    (() => {
      if (window.__orbeConsoleInstalled) return;
      Object.defineProperty(window, "__orbeConsoleInstalled", { value: true, configurable: false });
      const bfcacheToken = "\(bfcacheToken)";
      const _now = Date.now.bind(Date);
      const _rand = Math.random.bind(Math);
      const _perfNow = (typeof performance !== "undefined" && typeof performance.now === "function")
        ? performance.now.bind(performance) : _now;
      const _addEventListener = EventTarget.prototype.addEventListener;
      const _WeakMap = WeakMap;
      const _WeakSet = WeakSet;
      const _wmGet = WeakMap.prototype.get;
      const _wmSet = WeakMap.prototype.set;
      const _wmDelete = WeakMap.prototype.delete;
      const _wsHas = WeakSet.prototype.has;
      const _wsAdd = WeakSet.prototype.add;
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

      let docSeq = 0;
      const makeDocId = () => `${++docSeq}-${_now()}-${_rand().toString(36).slice(2, 10)}`;
      let docId = makeDocId();
      const capStr = (s, limit) => {
        if (typeof s !== "string") return "";
        return s.length > limit ? s.slice(0, limit) : s;
      };
      const post = (payload) => {
        try {
          if (_postMessage) _postMessage(payload);
        } catch (_) {}
      };
      const currentHref = () => {
        try {
          return typeof location !== "undefined" ? capStr(String(location.href || ""), \(maxSrc)) : "";
        } catch (_) {
          return "";
        }
      };
      const postDocumentStart = () => {
        post({ kind: "documentStart", docId, url: currentHref() });
      };
      const postBFCacheRestore = () => {
        post({ kind: "bfcacheRestore", docId, token: bfcacheToken, url: currentHref() });
      };
    \(bootstrapFormatter)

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
        if (readPersisted(ev)) bfcacheState = 1;
      }, true);
      _addEventListener.call(window, "visibilitychange", (ev) => {
        if (readTarget(ev) !== document) return;
        if (bfcacheState === 1 && readVisState() === "visible") {
          bfcacheState = 2;
          docId = makeDocId();
          postBFCacheRestore();
        }
      }, true);
      _addEventListener.call(window, "pageshow", (ev) => {
        if (!readPersisted(ev)) return;
        if (bfcacheState === 2) {
          bfcacheState = 0;
          return;
        }
        bfcacheState = 0;
        docId = makeDocId();
        postBFCacheRestore();
      }, true);

      const MAX_CONSOLE_ARGS = 64;
      for (const level of ["log", "info", "debug", "warn", "error"]) {
        const orig = console[level];
        if (typeof orig !== "function") continue;
        console[level] = function (...args) {
          try {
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
              kind: "console", docId, level,
              message: capStr(parts.join(" "), \(maxMsg)),
              source: ""
            });
          } catch (_) {}
          return orig.apply(this, args);
        };
      }

      _addEventListener.call(window, "error", (ev) => {
        try {
          const err = ev && ev.error;
          const msg = err ? fmtErr(err) : ((ev && ev.message) || "Uncaught error");
          const src = ev && ev.filename ? `${ev.filename}:${ev.lineno || 0}:${ev.colno || 0}` : "";
          post({
            kind: "console", docId, level: "error",
            message: capStr(\(tagStr)(msg), \(maxMsg)),
            source: capStr(src, \(maxSrc))
          });
        } catch (_) {}
      });

      _addEventListener.call(window, "unhandledrejection", (ev) => {
        try {
          const reason = ev ? ev.reason : undefined;
          const msg = `Unhandled Promise Rejection: ${fmt(reason)}`;
          post({
            kind: "console", docId, level: "error",
            message: capStr(msg, \(maxMsg)),
            source: ""
          });
        } catch (_) {}
      });

      if (typeof window.fetch === "function") {
        const origFetch = window.fetch.bind(window);
        window.fetch = function (input, init) {
          const reqDocId = docId;
          let started = 0;
          let reqUrl = "";
          let method = "GET";
          let signal = null;
          try { started = _perfNow(); } catch (_) {}
          try {
            if (typeof input === "string") {
              reqUrl = input;
            } else if (input && typeof input === "object" && "url" in input) {
              reqUrl = \(tagStr)(input.url);
            } else {
              reqUrl = \(tagStr)(input);
            }
          } catch (_) {}
          try {
            const rawMethod = (init && init.method != null) ? init.method
              : (input && typeof input === "object" && input.method != null ? input.method : "GET");
            method = capStr(\(tagStr)(rawMethod).toUpperCase(), 64);
          } catch (_) {}
          try {
            signal = (init && init.signal !== undefined)
              ? init.signal
              : (input && typeof input === "object" ? input.signal : null);
          } catch (_) {}
          const safeUrl = capStr(reqUrl, \(maxSrc));
          const promise = origFetch(input, init);
          try {
            const onFulfilled = (res) => {
              try {
                const durationMs = Math.max(0, Math.round(_perfNow() - started));
                const resType = res && typeof res.type === "string" ? res.type : "";
                const opaque = resType === "opaque" || resType === "opaqueredirect";
                post({
                  kind: "network", docId: reqDocId, transport: "fetch", method, url: safeUrl,
                  status: (res && res.status) || 0,
                  statusText: capStr(String((res && res.statusText) || ""), 256),
                  durationMs, aborted: false, opaque
                });
              } catch (_) {}
            };
            const onRejected = (err) => {
              try {
                const durationMs = Math.max(0, Math.round(_perfNow() - started));
                let errName = "";
                try {
                  errName = err && typeof err === "object" && err.name ? \(tagStr)(err.name) : "";
                } catch (_) {}
                let sigAborted = false;
                let sigReason;
                try {
                  if (signal && signal.aborted) {
                    sigAborted = true;
                    sigReason = signal.reason;
                  }
                } catch (_) {}
                let reasonName = "";
                try {
                  reasonName = sigReason && typeof sigReason === "object" && sigReason.name
                    ? \(tagStr)(sigReason.name) : "";
                } catch (_) {}
                const isTimeout = errName === "TimeoutError" || reasonName === "TimeoutError";
                const isAbort = !isTimeout && (errName === "AbortError" || sigAborted);
                let statusText = "Network error";
                if (isAbort) {
                  statusText = "aborted";
                } else if (isTimeout) {
                  statusText = "Timeout";
                } else {
                  let msg = "";
                  try {
                    msg = err && typeof err === "object" && err.message
                      ? \(tagStr)(err.message) : "";
                  } catch (_) {}
                  statusText = msg
                    || (err !== undefined && err !== null ? \(tagStr)(err) : "Network error");
                }
                post({
                  kind: "network", docId: reqDocId, transport: "fetch", method, url: safeUrl,
                  status: 0, statusText: capStr(statusText, 256),
                  durationMs, aborted: isAbort, opaque: false
                });
              } catch (_) {}
            };
            if (promise instanceof Promise) {
              _promiseThen.call(promise, onFulfilled, onRejected);
            } else if (promise && typeof promise.then === "function") {
              promise.then(onFulfilled, onRejected);
            }
          } catch (_) {}
          return promise;
        };
      }

      if (typeof XMLHttpRequest !== "undefined") {
        const meta = new _WeakMap();
        const active = new _WeakMap();
        const deferredFailure = new _WeakMap();
        const attached = new _WeakSet();
        const getReadyState = (xhr) => {
          try { return _xhrReadyStateGet ? _xhrReadyStateGet.call(xhr) : xhr.readyState; } catch (_) { return 0; }
        };
        const getStatus = (xhr) => {
          try { return (_xhrStatusGet ? _xhrStatusGet.call(xhr) : xhr.status) || 0; } catch (_) { return 0; }
        };
        const getStatusText = (xhr) => {
          try { return capStr(String((_xhrStatusTextGet ? _xhrStatusTextGet.call(xhr) : xhr.statusText) || ""), 256); } catch (_) { return ""; }
        };
        const reportState = (state, status, statusText, aborted) => {
          if (!state || state.reported) return;
          state.reported = true;
          try {
            const durationMs = Math.max(0, Math.round(_perfNow() - state.started));
            post({
              kind: "network", docId: state.docId, transport: "xhr", method: state.method,
              url: state.url, status, statusText: capStr(statusText, 256),
              durationMs, aborted, opaque: false
            });
          } catch (_) {}
        };
        const ensureAttached = (xhr) => {
          if (_wsHas.call(attached, xhr)) return;
          _wsAdd.call(attached, xhr);
          const finish = (statusFn, textFn, aborted, isFailure) => {
            try {
              if (getReadyState(xhr) !== 4) {
                if (!isFailure) return;
                const deferred = _wmGet.call(deferredFailure, xhr);
                if (!deferred || deferred.reported) return;
                _wmDelete.call(deferredFailure, xhr);
                reportState(deferred, 0, textFn(), aborted);
                return;
              }
              _wmDelete.call(deferredFailure, xhr);
              const state = _wmGet.call(active, xhr);
              if (!state || state.reported) return;
              _wmDelete.call(active, xhr);
              reportState(state, statusFn(), textFn(), aborted);
            } catch (_) {}
          };
          _addEventListener.call(xhr, "load", () => finish(
            () => getStatus(xhr),
            () => getStatusText(xhr),
            false,
            false
          ));
          _addEventListener.call(xhr, "error", () => finish(() => 0, () => "Network error", false, true));
          _addEventListener.call(xhr, "timeout", () => finish(() => 0, () => "Timeout", false, true));
          _addEventListener.call(xhr, "abort", () => finish(() => 0, () => "aborted", true, true));
        };
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          let prev = null;
          let pendingFailure = null;
          try {
            ensureAttached(this);
            _wmDelete.call(deferredFailure, this);
            prev = _wmGet.call(active, this);
            if (prev && !prev.reported && getReadyState(this) === 4) {
              const prevStatus = getStatus(this);
              if (prevStatus > 0) {
                _wmDelete.call(active, this);
                reportState(prev, prevStatus, getStatusText(this), false);
              } else {
                pendingFailure = prev;
              }
            }
            _wmSet.call(meta, this, {
              method: capStr(\(tagStr)(method || "GET").toUpperCase(), 64),
              url: capStr(\(tagStr)(url || ""), \(maxSrc))
            });
          } catch (_) {}
          const res = origOpen.apply(this, arguments);
          try {
            if (prev && _wmGet.call(active, this) === prev) {
              _wmDelete.call(active, this);
            }
            if (pendingFailure && !pendingFailure.reported) {
              _wmSet.call(deferredFailure, this, pendingFailure);
            }
          } catch (_) {}
          return res;
        };
        XMLHttpRequest.prototype.send = function () {
          let state = null;
          try {
            ensureAttached(this);
            const info = _wmGet.call(meta, this) || { method: "GET", url: "" };
            state = {
              docId,
              method: info.method,
              url: info.url,
              started: _perfNow(),
              reported: false
            };
            _wmSet.call(active, this, state);
          } catch (_) {}
          try {
            return origSend.apply(this, arguments);
          } catch (err) {
            try {
              if (state && _wmGet.call(active, this) === state) _wmDelete.call(active, this);
            } catch (_) {}
            throw err;
          }
        };
      }
    })();
    """
  }
}
