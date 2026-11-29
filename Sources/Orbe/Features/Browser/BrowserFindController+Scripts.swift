import Foundation

/// `BrowserFindController` が隔離 `WKContentWorld` で実行する CSS Custom Highlight API 検索スクリプト。
extension BrowserFindController {
  static let clearScript = """
    try {
      if (typeof CSS !== "undefined" && CSS.highlights) {
        CSS.highlights.delete("orbe-find-all");
        CSS.highlights.delete("orbe-find-current");
      }
    } catch (_) {}
    globalThis.__orbeFind = null;
    return { total: 0, currentIndex: 0, truncated: false };
    """

  private static let coreHelpers = """
    const SKIP_TAGS = new Set(["SCRIPT", "STYLE", "NOSCRIPT", "TEMPLATE", "TEXTAREA", "TITLE", "HEAD"]);
    const INLINE_DISPLAYS = new Set([
      "inline", "inline-block", "inline-flex", "inline-grid", "inline-table", "ruby", "ruby-text", "contents"
    ]);
    const STYLE_CSS = `
      ::highlight(orbe-find-all) { background-color: #ffe484; color: #1a1721; }
      ::highlight(orbe-find-current) { background-color: #f59e0b; color: #ffffff; }
    `;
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
      } catch (_) {}
    };
    const isHiddenElement = (el) => {
      if (el.hidden) return true;
      try {
        const cs = getComputedStyle(el);
        return cs.display === "none" || cs.visibility === "hidden" || cs.visibility === "collapse";
      } catch (_) {
        return false;
      }
    };
    const isBlockBoundary = (el) => {
      if (el.tagName === "BR" || el.tagName === "HR") return true;
      try {
        const display = getComputedStyle(el).display;
        return !INLINE_DISPLAYS.has(display);
      } catch (_) {
        return true;
      }
    };
    const collectGroups = () => {
      ensureStyle(document);
      const groups = [];
      let current = [];
      const flush = () => {
        if (current.length > 0) {
          groups.push(current);
          current = [];
        }
      };
      const walk = (node) => {
        if (!node) return;
        if (node.nodeType === Node.TEXT_NODE) {
          if (node.nodeValue && node.nodeValue.length > 0) current.push(node);
          return;
        }
        if (node.nodeType === Node.ELEMENT_NODE) {
          if (SKIP_TAGS.has(node.tagName) || isHiddenElement(node)) return;
          const block = isBlockBoundary(node);
          if (block) flush();
          if (node.shadowRoot) {
            ensureStyle(node.shadowRoot);
            for (const child of node.shadowRoot.childNodes) walk(child);
            flush();
          }
          for (const child of node.childNodes) walk(child);
          if (block) flush();
          return;
        }
        if (node.nodeType === Node.DOCUMENT_NODE || node.nodeType === Node.DOCUMENT_FRAGMENT_NODE) {
          for (const child of node.childNodes) walk(child);
          flush();
        }
      };
      walk(document.body || document.documentElement);
      flush();
      return groups;
    };
    const findInGroups = (needle, limit) => {
      const lowerNeedle = needle.toLowerCase();
      if (!lowerNeedle) return { ranges: [], truncated: false };
      const groups = collectGroups();
      const ranges = [];
      let truncated = false;
      for (const nodes of groups) {
        let lowerBuf = "";
        const mapNode = [];
        const mapOffset = [];
        const mapEndOffset = [];
        for (let nIdx = 0; nIdx < nodes.length; nIdx++) {
          const text = nodes[nIdx].nodeValue || "";
          for (let i = 0; i < text.length; i++) {
            const low = text[i].toLowerCase();
            for (let j = 0; j < low.length; j++) {
              lowerBuf += low[j];
              mapNode.push(nIdx);
              mapOffset.push(i);
              mapEndOffset.push(i + 1);
            }
          }
        }
        let pos = 0;
        while (pos <= lowerBuf.length - lowerNeedle.length) {
          const found = lowerBuf.indexOf(lowerNeedle, pos);
          if (found === -1) break;
          if (ranges.length >= limit) {
            truncated = true;
            return { ranges, truncated };
          }
          const endIdx = found + lowerNeedle.length - 1;
          const range = document.createRange();
          range.setStart(nodes[mapNode[found]], mapOffset[found]);
          range.setEnd(nodes[mapNode[endIdx]], mapEndOffset[endIdx]);
          ranges.push(range);
          pos = found + lowerNeedle.length;
        }
      }
      return { ranges, truncated };
    };
    const scrollRangeIntoView = (range) => {
      try {
        const rect = range.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) return;
        let container = range.startContainer.nodeType === Node.ELEMENT_NODE
          ? range.startContainer : range.startContainer.parentElement;
        while (container && container !== document.body && container !== document.documentElement) {
          const cs = getComputedStyle(container);
          if ((cs.overflowY === "auto" || cs.overflowY === "scroll")
            && container.scrollHeight > container.clientHeight) {
            const cRect = container.getBoundingClientRect();
            if (rect.top < cRect.top + 8 || rect.bottom > cRect.bottom - 8) {
              const targetTop = container.scrollTop + (rect.top - cRect.top)
                - (container.clientHeight - rect.height) / 2;
              container.scrollTo({ top: Math.max(0, targetTop), behavior: "instant" });
            }
            return;
          }
          container = container.parentElement;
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
    \(coreHelpers)
    const { ranges, truncated } = findInGroups(String(query || ""), Number(limit || 2000));
    const currentIndex = 0;
    globalThis.__orbeFind = { query: String(query || ""), ranges, currentIndex, truncated };
    paintHighlights(ranges, currentIndex);
    if (ranges.length > 0) scrollRangeIntoView(ranges[currentIndex]);
    return { total: ranges.length, currentIndex, truncated };
    """

  static let stepScript = """
    \(coreHelpers)
    let state = globalThis.__orbeFind;
    const targetQuery = String(query || "");
    const needsRebuild = !state || state.query !== targetQuery
      || state.ranges.some((r) => !r.startContainer.isConnected);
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
      truncated: state.truncated
    };
    """
}
