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

  private static let bootstrapFormatter = makeFormatterSource(
    FormatterConfig(
      fnName: "fmt", errFnName: "fmtErr", tagFnName: "safeTag",
      quoteTopLevelStrings: false, maxDepth: 2, maxItems: 20, maxKeys: 20))

  private static func makeBootstrapSource(bfcacheToken: String) -> String {
    """
    (() => {
      if (window.__orbeConsoleInstalled) return;
      Object.defineProperty(window, "__orbeConsoleInstalled", { value: true, configurable: false });
      const bfcacheToken = "\(bfcacheToken)";
      const makeDocId = () => `${Date.now()}-${Math.random().toString(36).slice(2, 10)}`;
      let docId = makeDocId();
      const post = (payload) => {
        try {
          const h = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers["\(BrowserConsoleLog.messageHandlerName)"];
          if (h) h.postMessage(payload);
        } catch (_) {}
      };
      const postDocumentStart = () => {
        post({
          kind: "documentStart",
          docId,
          url: typeof location !== "undefined" ? String(location.href || "") : ""
        });
      };
      const postBFCacheRestore = () => {
        post({
          kind: "bfcacheRestore",
          docId,
          token: bfcacheToken,
          url: typeof location !== "undefined" ? String(location.href || "") : ""
        });
      };
    \(bootstrapFormatter)

      postDocumentStart();
      let bfcacheState = 0; // 0: idle, 1: persisted-hidden, 2: rotated-at-visibility
      window.addEventListener("pagehide", (ev) => {
        if (ev && ev.persisted) bfcacheState = 1;
      }, true);
      window.addEventListener("visibilitychange", (ev) => {
        if (!ev || ev.target !== document) return;
        if (bfcacheState === 1 && document.visibilityState === "visible") {
          bfcacheState = 2;
          docId = makeDocId();
          postBFCacheRestore();
        }
      }, true);
      window.addEventListener("pageshow", (ev) => {
        if (!ev || !ev.persisted) return;
        if (bfcacheState === 2) {
          bfcacheState = 0;
          return;
        }
        bfcacheState = 0;
        docId = makeDocId();
        postBFCacheRestore();
      }, true);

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
        try {
          const err = ev && ev.error;
          const msg = err ? fmtErr(err) : ((ev && ev.message) || "Uncaught error");
          const src = ev && ev.filename ? `${ev.filename}:${ev.lineno || 0}:${ev.colno || 0}` : "";
          post({ kind: "console", docId, level: "error", message: safeTagStr(msg), source: src });
        } catch (_) {}
      });

      window.addEventListener("unhandledrejection", (ev) => {
        try {
          const reason = ev ? ev.reason : undefined;
          const msg = `Unhandled Promise Rejection: ${fmt(reason)}`;
          post({ kind: "console", docId, level: "error", message: msg, source: "" });
        } catch (_) {}
      });

      if (typeof window.fetch === "function") {
        const origFetch = window.fetch.bind(window);
        window.fetch = function (input, init) {
          const reqDocId = docId;
          const started = performance.now();
          let reqUrl = "";
          let method = "GET";
          let signal = null;
          try {
            if (typeof input === "string") {
              reqUrl = input;
            } else if (input && typeof input === "object" && "url" in input) {
              reqUrl = safeTagStr(input.url);
            } else {
              reqUrl = safeTagStr(input);
            }
          } catch (_) {}
          try {
            const rawMethod = (init && init.method != null) ? init.method
              : (input && typeof input === "object" && input.method != null ? input.method : "GET");
            method = safeTagStr(rawMethod).toUpperCase();
          } catch (_) {}
          try {
            signal = (init && init.signal !== undefined)
              ? init.signal
              : (input && typeof input === "object" ? input.signal : null);
          } catch (_) {}
          return origFetch(input, init).then(
            (res) => {
              try {
                const durationMs = Math.round(performance.now() - started);
                const resType = res && typeof res.type === "string" ? res.type : "";
                const opaque = resType === "opaque" || resType === "opaqueredirect";
                post({
                  kind: "network", docId: reqDocId, transport: "fetch", method, url: reqUrl,
                  status: (res && res.status) || 0, statusText: (res && res.statusText) || "",
                  durationMs, aborted: false, opaque
                });
              } catch (_) {}
              return res;
            },
            (err) => {
              try {
                const durationMs = Math.round(performance.now() - started);
                let errName = "";
                try {
                  errName = err && typeof err === "object" && err.name ? safeTagStr(err.name) : "";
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
                    ? safeTagStr(sigReason.name) : "";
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
                      ? safeTagStr(err.message) : "";
                  } catch (_) {}
                  statusText = msg
                    || (err !== undefined && err !== null ? safeTagStr(err) : "Network error");
                }
                post({
                  kind: "network", docId: reqDocId, transport: "fetch", method, url: reqUrl,
                  status: 0, statusText, durationMs, aborted: isAbort, opaque: false
                });
              } catch (_) {}
              throw err;
            }
          );
        };
      }

      if (typeof XMLHttpRequest !== "undefined") {
        const meta = new WeakMap();
        const active = new WeakMap();
        const deferredFailure = new WeakMap();
        const attached = new WeakSet();
        const reportState = (state, status, statusText, aborted) => {
          if (!state || state.reported) return;
          state.reported = true;
          try {
            const durationMs = Math.round(performance.now() - state.started);
            post({
              kind: "network", docId: state.docId, transport: "xhr", method: state.method,
              url: state.url, status, statusText, durationMs, aborted, opaque: false
            });
          } catch (_) {}
        };
        const ensureAttached = (xhr) => {
          if (attached.has(xhr)) return;
          attached.add(xhr);
          const finish = (statusFn, textFn, aborted, isFailure) => {
            if (xhr.readyState !== 4) {
              if (!isFailure) return;
              const deferred = deferredFailure.get(xhr);
              if (!deferred || deferred.reported) return;
              deferredFailure.delete(xhr);
              reportState(deferred, 0, textFn(), aborted);
              return;
            }
            deferredFailure.delete(xhr);
            const state = active.get(xhr);
            if (!state || state.reported) return;
            active.delete(xhr);
            reportState(state, statusFn(), textFn(), aborted);
          };
          xhr.addEventListener("load", () => finish(
            () => xhr.status || 0,
            () => xhr.statusText || "",
            false,
            false
          ));
          xhr.addEventListener("error", () => finish(() => 0, () => "Network error", false, true));
          xhr.addEventListener("timeout", () => finish(() => 0, () => "Timeout", false, true));
          xhr.addEventListener("abort", () => finish(() => 0, () => "aborted", true, true));
        };
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          ensureAttached(this);
          deferredFailure.delete(this);
          const prev = active.get(this);
          let pendingFailure = null;
          if (prev && !prev.reported) {
            try {
              if (this.readyState === 4) {
                if (this.status > 0) {
                  active.delete(this);
                  reportState(prev, this.status, this.statusText || "", false);
                } else {
                  pendingFailure = prev;
                }
              }
            } catch (_) {}
          }
          try {
            meta.set(this, {
              method: safeTagStr(method || "GET").toUpperCase(),
              url: safeTagStr(url || "")
            });
          } catch (_) {}
          const res = origOpen.apply(this, arguments);
          if (prev && active.get(this) === prev) {
            active.delete(this);
          }
          if (pendingFailure && !pendingFailure.reported) {
            deferredFailure.set(this, pendingFailure);
          }
          return res;
        };
        XMLHttpRequest.prototype.send = function () {
          ensureAttached(this);
          const info = meta.get(this) || { method: "GET", url: "" };
          const state = {
            docId,
            method: info.method,
            url: info.url,
            started: performance.now(),
            reported: false
          };
          active.set(this, state);
          try {
            return origSend.apply(this, arguments);
          } catch (err) {
            if (active.get(this) === state) active.delete(this);
            throw err;
          }
        };
      }
    })();
    """
  }
}
