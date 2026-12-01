import Foundation

/// `BrowserFindController` が隔離 `WKContentWorld` で実行する CSS Custom Highlight API 検索スクリプト。
extension BrowserFindController {
  private static let cleanupHelper = """
    const cleanupFind = () => {
      try {
        if (typeof CSS !== "undefined" && CSS.highlights) {
          CSS.highlights.delete("orbe-find-all");
          CSS.highlights.delete("orbe-find-current");
        }
      } catch (_) {}
      try {
        const sheet = globalThis.__orbeFindSheet;
        if (sheet) {
          const removeFrom = (root) => {
            try {
              if (root && "adoptedStyleSheets" in root && root.adoptedStyleSheets.includes(sheet)) {
                root.adoptedStyleSheets = root.adoptedStyleSheets.filter((s) => s !== sheet);
              }
            } catch (_) {}
          };
          removeFrom(document);
          const refs = globalThis.__orbeFindRootRefs;
          if (Array.isArray(refs)) {
            for (const ref of refs) {
              const r = ref && typeof ref.deref === "function" ? ref.deref() : null;
              if (r && r !== document) removeFrom(r);
            }
          }
        }
      } catch (_) {}
      globalThis.__orbeFindRootRefs = null;
      globalThis.__orbeFindRootSet = null;
      globalThis.__orbeFindSheet = null;
      globalThis.__orbeFind = null;
    };
    """

  static let clearScript = """
    \(cleanupHelper)
    cleanupFind();
    return { total: 0, currentIndex: 0, truncated: false };
    """

  private static let coreHelpers = """
    \(cleanupHelper)
    const SKIP_TAGS = new Set([
      "script", "style", "noscript", "template", "textarea",
      "title", "head", "desc", "defs", "metadata",
      "select", "iframe", "canvas", "audio", "video", "object"
    ]);
    const INLINE_DISPLAYS = new Set([
      "inline", "inline-block", "inline-flex", "inline-grid", "inline-table", "ruby", "ruby-text", "contents"
    ]);
    const NON_CV_HIDDEN_DISPLAYS = new Set([
      "inline", "contents", "ruby", "ruby-base", "ruby-text",
      "ruby-base-container", "ruby-text-container",
      "table", "inline-table", "table-cell",
      "table-row", "table-row-group", "table-header-group", "table-footer-group"
    ]);
    const STYLE_CSS = `
      ::highlight(orbe-find-all) { background-color: #ffe484; color: #1a1721; }
      ::highlight(orbe-find-current) { background-color: #f59e0b; color: #ffffff; }
    `;
    const elemName = (el) => el.localName || (el.tagName ? el.tagName.toLowerCase() : "");
    const ensurePageHideCleanup = () => {
      if (globalThis.__orbeFindPageHideBound) return;
      globalThis.__orbeFindPageHideBound = true;
      try {
        window.addEventListener("pagehide", () => { cleanupFind(); });
      } catch (_) {}
    };
    const ensureStyle = (root) => {
      try {
        if (!root || !("adoptedStyleSheets" in root)) return;
        if (!globalThis.__orbeFindSheet) {
          const sheet = new CSSStyleSheet();
          sheet.replaceSync(STYLE_CSS);
          globalThis.__orbeFindSheet = sheet;
        }
        const sheet = globalThis.__orbeFindSheet;
        if (!root.adoptedStyleSheets.includes(sheet)) {
          root.adoptedStyleSheets = [...root.adoptedStyleSheets, sheet];
        }
        if (!globalThis.__orbeFindRootSet) {
          globalThis.__orbeFindRootSet = new WeakSet();
          globalThis.__orbeFindRootRefs = [];
        }
        if (!globalThis.__orbeFindRootSet.has(root)) {
          globalThis.__orbeFindRootSet.add(root);
          globalThis.__orbeFindRootRefs.push(new WeakRef(root));
        }
      } catch (_) {}
    };
    const collectGroups = () => {
      ensureStyle(document);
      const groups = [];
      let current = [];
      let currentRoot = null;
      const flush = () => {
        if (current.length > 0) {
          groups.push(current);
          current = [];
        }
        currentRoot = null;
      };
      const hasInterveningContent = (prev, next) => {
        if (!prev || !next || prev.parentNode !== next.parentNode) return true;
        let sib = prev.nextSibling;
        while (sib && sib !== next) {
          if (sib.nodeType === Node.ELEMENT_NODE) return true;
          if (sib.nodeType === Node.TEXT_NODE && sib.nodeValue && /[^\\t\\n\\f\\r ]/.test(sib.nodeValue)) {
            return true;
          }
          sib = sib.nextSibling;
        }
        return sib !== next;
      };
      const pushSegment = (node, start, end, ws, root) => {
        if (end <= start) return;
        if (current.length > 0) {
          const prev = current[current.length - 1];
          if (currentRoot !== root) {
            flush();
          } else if (prev.node === node) {
            if (start < prev.end) flush();
          } else if (!(prev.node.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
            flush();
          }
        }
        currentRoot = root;
        current.push({ node, start, end, ws });
      };
      const pushText = (node, ws) => {
        const val = node.nodeValue;
        if (!val || val.length === 0) return;
        const root = node.getRootNode ? node.getRootNode() : document;
        if (ws === "pre-line") {
          let segStart = 0;
          for (let i = 0; i < val.length; i++) {
            const c = val.charCodeAt(i);
            if (c === 10 || c === 13) {
              pushSegment(node, segStart, i, ws, root);
              flush();
              if (c === 13 && i + 1 < val.length && val.charCodeAt(i + 1) === 10) i++;
              segStart = i + 1;
            }
          }
          pushSegment(node, segStart, val.length, ws, root);
          return;
        }
        pushSegment(node, 0, val.length, ws, root);
      };
      const walk = (node, visible, ws) => {
        if (!node) return;
        const nt = node.nodeType;
        if (nt === Node.TEXT_NODE) {
          if (visible) pushText(node, ws);
          return;
        }
        if (nt === Node.ELEMENT_NODE) {
          const tag = elemName(node);
          if (SKIP_TAGS.has(tag)) return;
          let cs = null;
          try { cs = getComputedStyle(node); } catch (_) {}
          const isOuterSVG = tag === "svg"
            && (!node.parentElement
              || node.parentElement.namespaceURI !== "http://www.w3.org/2000/svg");
          if (node.hidden || (cs && (cs.display === "none"
            || (cs.contentVisibility === "hidden"
              && (isOuterSVG || !NON_CV_HIDDEN_DISPLAYS.has(cs.display)))))) return;
          const nextVisible = cs ? cs.visibility === "visible" : visible;
          const nextWS = (cs && cs.whiteSpace) || ws;
          if (tag === "br" || tag === "hr") {
            flush();
            return;
          }
          const block = cs ? !INLINE_DISPLAYS.has(cs.display) : true;
          if (block) flush();
          if (tag === "details" && !node.open) {
            for (const child of node.childNodes) {
              if (child.nodeType === Node.ELEMENT_NODE && elemName(child) === "summary") {
                walk(child, nextVisible, nextWS);
                break;
              }
            }
            if (block) flush();
            return;
          }
          if (node.shadowRoot) {
            flush();
            ensureStyle(node.shadowRoot);
            for (const child of node.shadowRoot.childNodes) walk(child, nextVisible, nextWS);
            flush();
            return;
          }
          if (tag === "slot" && typeof node.assignedNodes === "function") {
            const assigned = node.assignedNodes({ flatten: false });
            if (assigned.length > 0) {
              flush();
              for (let i = 0; i < assigned.length; i++) {
                if (i > 0 && hasInterveningContent(assigned[i - 1], assigned[i])) flush();
                walk(assigned[i], nextVisible, nextWS);
              }
              flush();
            } else {
              for (const child of node.childNodes) walk(child, nextVisible, nextWS);
              if (block) flush();
            }
            return;
          }
          for (const child of node.childNodes) walk(child, nextVisible, nextWS);
          if (block) flush();
          return;
        }
        if (nt === Node.DOCUMENT_NODE || nt === Node.DOCUMENT_FRAGMENT_NODE) {
          for (const child of node.childNodes) walk(child, visible, ws);
          flush();
        }
      };
      walk(document.body || document.documentElement, true, "normal");
      flush();
      return groups;
    };
    \(matchingHelpers)
    const composedParent = (node) => {
      if (!node) return null;
      if (node.assignedSlot) return node.assignedSlot;
      const parent = node.parentNode;
      if (!parent) return null;
      if (parent.nodeType === Node.DOCUMENT_FRAGMENT_NODE && parent.host) return parent.host;
      return parent;
    };
    const scrollRangeIntoView = (range) => {
      try {
        let rect = range.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) return;
        let node = range.startContainer.nodeType === Node.ELEMENT_NODE
          ? range.startContainer : composedParent(range.startContainer);
        while (node && node !== document.body && node !== document.documentElement && node !== document) {
          if (node.nodeType === Node.ELEMENT_NODE) {
            const cs = getComputedStyle(node);
            if ((cs.overflowY === "auto" || cs.overflowY === "scroll")
              && node.scrollHeight > node.clientHeight) {
              const cRect = node.getBoundingClientRect();
              if (rect.top < cRect.top + 8 || rect.bottom > cRect.bottom - 8) {
                const targetTop = node.scrollTop + (rect.top - cRect.top)
                  - (node.clientHeight - rect.height) / 2;
                node.scrollTo({ top: Math.max(0, targetTop), behavior: "instant" });
                rect = range.getBoundingClientRect();
              }
            }
          }
          node = composedParent(node);
        }
        if (rect.top < 12 || rect.bottom > window.innerHeight - 12) {
          const targetY = window.scrollY + rect.top - (window.innerHeight - rect.height) / 2;
          window.scrollTo({ top: Math.max(0, targetY), behavior: "instant" });
        }
      } catch (_) {}
    };
    const paintHighlights = (ranges, currentIndex) => {
      try {
        if (typeof CSS === "undefined" || !CSS.highlights || typeof Highlight === "undefined") return;
        if (ranges.length === 0) {
          CSS.highlights.delete("orbe-find-all");
          CSS.highlights.delete("orbe-find-current");
          return;
        }
        const allH = new Highlight(...ranges);
        allH.priority = 0;
        const curH = new Highlight(ranges[currentIndex]);
        curH.priority = 1;
        CSS.highlights.set("orbe-find-all", allH);
        CSS.highlights.set("orbe-find-current", curH);
      } catch (_) {}
    };
    """

  static let searchScript = """
    const currentOrigin = typeof window.origin === "string" ? window.origin : "null";
    if (expectedOrigin != null && (currentOrigin !== expectedOrigin || currentOrigin === "null")) {
      return { skipped: true, origin: currentOrigin };
    }
    \(coreHelpers)
    ensurePageHideCleanup();
    const { ranges, truncated } = findInGroups(String(query || ""), Number(limit || 2000));
    const currentIndex = 0;
    globalThis.__orbeFind = { query: String(query || ""), ranges, currentIndex, truncated };
    paintHighlights(ranges, currentIndex);
    if (ranges.length > 0) scrollRangeIntoView(ranges[currentIndex]);
    return { total: ranges.length, currentIndex, truncated, origin: currentOrigin };
    """

  static let stepScript = """
    const currentOrigin = typeof window.origin === "string" ? window.origin : "null";
    \(coreHelpers)
    ensurePageHideCleanup();
    let state = globalThis.__orbeFind;
    const targetQuery = String(query || "");
    const needsRebuild = !state || state.query !== targetQuery
      || state.ranges.length === 0
      || state.ranges.some((r) => !r.startContainer.isConnected || !r.endContainer.isConnected || r.collapsed);
    if (needsRebuild) {
      const { ranges, truncated } = findInGroups(targetQuery, Number(limit || 2000));
      state = { query: targetQuery, ranges, currentIndex: 0, truncated };
    } else if (state.ranges.length > 0) {
      const step = Number(delta || 1);
      const len = state.ranges.length;
      state.currentIndex = ((state.currentIndex + step) % len + len) % len;
    }
    globalThis.__orbeFind = state;
    paintHighlights(state.ranges, state.currentIndex);
    if (state.ranges.length > 0) scrollRangeIntoView(state.ranges[state.currentIndex]);
    return {
      total: state.ranges.length,
      currentIndex: state.currentIndex,
      truncated: state.truncated,
      origin: currentOrigin
    };
    """
}
