import Foundation
import WebKit

/// `BrowserConsoleLog` がメインフレームへ注入する Console / Network 収集用 `WKUserScript`。
extension BrowserConsoleLog {
  static func makeBootstrapScript() -> WKUserScript {
    WKUserScript(
      source: bootstrapSource, injectionTime: .atDocumentStart,
      forMainFrameOnly: true, in: .page)
  }

  private static let bootstrapFormatter = makeFormatterSource(
    FormatterConfig(
      fnName: "fmt", errFnName: "fmtErr", tagFnName: "safeTag",
      quoteTopLevelStrings: false, maxDepth: 2, maxItems: 20, maxKeys: 20))

  private static let bootstrapSource = """
    (() => {
      if (window.__orbeConsoleInstalled) return;
      Object.defineProperty(window, "__orbeConsoleInstalled", { value: true, configurable: false });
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
    \(bootstrapFormatter)

      postDocumentStart();
      window.addEventListener("pageshow", (ev) => {
        if (!ev || !ev.persisted) return;
        docId = makeDocId();
        postDocumentStart();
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
        const cleanups = new WeakMap();
        const detachListeners = (xhr) => {
          const fn = cleanups.get(xhr);
          if (fn) {
            cleanups.delete(xhr);
            try { fn(); } catch (_) {}
          }
        };
        const origOpen = XMLHttpRequest.prototype.open;
        const origSend = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function (method, url) {
          detachListeners(this);
          try {
            meta.set(this, {
              method: safeTagStr(method || "GET").toUpperCase(),
              url: safeTagStr(url || "")
            });
          } catch (_) {}
          return origOpen.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function () {
          detachListeners(this);
          const info = meta.get(this) || { method: "GET", url: "" };
          const reqDocId = docId;
          const started = performance.now();
          let reported = false;
          const onLoad = () => report(this.status || 0, this.statusText || "", false);
          const onError = () => report(0, "Network error", false);
          const onTimeout = () => report(0, "Timeout", false);
          const onAbort = () => report(0, "aborted", true);
          const cleanup = () => {
            this.removeEventListener("load", onLoad);
            this.removeEventListener("error", onError);
            this.removeEventListener("timeout", onTimeout);
            this.removeEventListener("abort", onAbort);
          };
          const report = (status, statusText, aborted) => {
            if (reported) return;
            reported = true;
            detachListeners(this);
            try {
              const durationMs = Math.round(performance.now() - started);
              post({
                kind: "network", docId: reqDocId, transport: "xhr", method: info.method,
                url: info.url, status, statusText, durationMs, aborted, opaque: false
              });
            } catch (_) {}
          };
          cleanups.set(this, cleanup);
          this.addEventListener("load", onLoad);
          this.addEventListener("error", onError);
          this.addEventListener("timeout", onTimeout);
          this.addEventListener("abort", onAbort);
          try {
            return origSend.apply(this, arguments);
          } catch (err) {
            detachListeners(this);
            throw err;
          }
        };
      }
    })();
    """
}
