import Foundation

/// `BrowserConsoleLog` の注入スクリプトのうち、`fetch` / `XMLHttpRequest` 収集フック生成部。
extension BrowserConsoleLog {
  static func bootstrapFetchHook(tagStr: String, maxSrc: Int) -> String {
    """
      if (typeof window.fetch === "function") {
        const origFetch = window.fetch;
        window.fetch = function () {
          \(bootstrapFetchRequestSetup(tagStr: tagStr, maxSrc: maxSrc))
          const promise = _fnApply.call(origFetch, window, arguments);
          try {
            \(bootstrapFetchCallbacks(tagStr: tagStr))
            const handleFulfilled = (res) => { onFulfilled(res); return res; };
            const handleRejected = (err) => { onRejected(err); throw err; };
            if (promise instanceof _Promise) {
              return _promiseThen.call(promise, handleFulfilled, handleRejected);
            }
            if (promise && typeof promise.then === "function") {
              return promise.then(handleFulfilled, handleRejected);
            }
          } catch (_) {}
          return promise;
        };
      }
    """
  }

  private static func bootstrapFetchRequestSetup(tagStr: String, maxSrc: Int) -> String {
    """
          const input = arguments.length > 0 ? arguments[0] : undefined;
          const init = arguments.length > 1 ? arguments[1] : undefined;
          const reqDocId = docId;
          let started = 0;
          let reqUrl = "";
          let method = "GET";
          let signal = null;
          try { started = _perfNow(); } catch (_) {}
          const inputIsObj = Boolean(input && typeof input === "object");
          try {
            if (typeof input === "string") {
              reqUrl = input;
            } else if (inputIsObj && "url" in input) {
              reqUrl = \(tagStr)(input.url);
            } else if (arguments.length > 0) {
              reqUrl = \(tagStr)(input);
            }
          } catch (_) {}
          try {
            const initMethod = init ? init.method : undefined;
            let rawMethod;
            if (initMethod != null) {
              rawMethod = initMethod;
            } else if (inputIsObj) {
              const inputMethod = input.method;
              rawMethod = inputMethod != null ? inputMethod : "GET";
            } else {
              rawMethod = "GET";
            }
            method = capStr(\(tagStr)(rawMethod).toUpperCase(), 64);
          } catch (_) {}
          try {
            const initSignal = init ? init.signal : undefined;
            if (initSignal !== undefined) {
              signal = initSignal;
            } else if (inputIsObj) {
              signal = input.signal;
            }
          } catch (_) {}
          const safeUrl = capStr(reqUrl, \(maxSrc));
    """
  }

  private static func bootstrapFetchCallbacks(tagStr: String) -> String {
    """
            const onFulfilled = (res) => {
              try {
                const durationMs = Math.max(0, Math.round(_perfNow() - started));
                const resType = res && typeof res.type === "string" ? res.type : "";
                const opaque = resType === "opaque" || resType === "opaqueredirect";
                postNetwork({
                  kind: "network", token: bridgeToken, docId: reqDocId, transport: "fetch",
                  method, url: safeUrl,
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
                postNetwork({
                  kind: "network", token: bridgeToken, docId: reqDocId, transport: "fetch",
                  method, url: safeUrl,
                  status: 0, statusText: capStr(statusText, 256),
                  durationMs, aborted: isAbort, opaque: false
                });
              } catch (_) {}
            };
    """
  }

  static func bootstrapXHRHook(tagStr: String, maxSrc: Int) -> String {
    """
      if (typeof XMLHttpRequest !== "undefined") {
        \(bootstrapXHRHelpers())
        \(bootstrapXHREnsureAttached())
        \(bootstrapXHRPrototypePatch(tagStr: tagStr, maxSrc: maxSrc))
      }
    """
  }

  private static func bootstrapXHRHelpers() -> String {
    """
        const meta = new _WeakMap();
        const active = new _WeakMap();
        const deferredFailure = new _WeakMap();
        const attached = new _WeakSet();
        const getReadyState = (xhr) => {
          try {
            return _xhrReadyStateGet ? _xhrReadyStateGet.call(xhr) : xhr.readyState;
          } catch (_) { return 0; }
        };
        const getStatus = (xhr) => {
          try {
            return (_xhrStatusGet ? _xhrStatusGet.call(xhr) : xhr.status) || 0;
          } catch (_) { return 0; }
        };
        const getStatusText = (xhr) => {
          try {
            const raw = _xhrStatusTextGet ? _xhrStatusTextGet.call(xhr) : xhr.statusText;
            return capStr(String(raw || ""), 256);
          } catch (_) { return ""; }
        };
        const reportState = (state, status, statusText, aborted) => {
          if (!state || state.reported) return;
          state.reported = true;
          try {
            const durationMs = Math.max(0, Math.round(_perfNow() - state.started));
            postNetwork({
              kind: "network", token: bridgeToken, docId: state.docId, transport: "xhr",
              method: state.method, url: state.url, status, statusText: capStr(statusText, 256),
              durationMs, aborted, opaque: false
            });
          } catch (_) {}
        };
    """
  }

  private static func bootstrapXHREnsureAttached() -> String {
    """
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
            () => getStatus(xhr), () => getStatusText(xhr), false, false
          ));
          _addEventListener.call(xhr, "error", () => finish(() => 0, () => "Network error", false, true));
          _addEventListener.call(xhr, "timeout", () => finish(() => 0, () => "Timeout", false, true));
          _addEventListener.call(xhr, "abort", () => finish(() => 0, () => "aborted", true, true));
        };
    """
  }

  private static func bootstrapXHRPrototypePatch(tagStr: String, maxSrc: Int) -> String {
    """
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
          const res = _fnApply.call(origOpen, this, arguments);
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
            return _fnApply.call(origSend, this, arguments);
          } catch (err) {
            try {
              if (state && _wmGet.call(active, this) === state) _wmDelete.call(active, this);
            } catch (_) {}
            throw err;
          }
        };
    """
  }
}
