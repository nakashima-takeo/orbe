import Foundation

/// `BrowserFindController` が隔離 `WKContentWorld` で実行する CSS Custom Highlight API 検索スクリプト。
extension BrowserFindController {
  private static let cleanupHelper = """
    const FIND_STATE_KEY = Symbol.for("orbe.browser.find");
    const getFindBag = () => {
      let bag = globalThis[FIND_STATE_KEY];
      if (!bag) {
        bag = { sheet: null, rootRefs: null, find: null, pageHideBound: false };
        globalThis[FIND_STATE_KEY] = bag;
      }
      return bag;
    };
    const _docAdopted = Object.getOwnPropertyDescriptor(Document.prototype, "adoptedStyleSheets");
    const _shadowAdopted = typeof ShadowRoot !== "undefined"
      ? Object.getOwnPropertyDescriptor(ShadowRoot.prototype, "adoptedStyleSheets") : null;
    const getAdoptedSheets = (root) => {
      if (root instanceof Document && _docAdopted && _docAdopted.get) return _docAdopted.get.call(root);
      if (typeof ShadowRoot !== "undefined" && root instanceof ShadowRoot && _shadowAdopted && _shadowAdopted.get) {
        return _shadowAdopted.get.call(root);
      }
      return null;
    };
    const setAdoptedSheets = (root, sheets) => {
      if (root instanceof Document && _docAdopted && _docAdopted.set) {
        _docAdopted.set.call(root, sheets);
      } else if (typeof ShadowRoot !== "undefined" && root instanceof ShadowRoot
        && _shadowAdopted && _shadowAdopted.set) {
        _shadowAdopted.set.call(root, sheets);
      }
    };
    const removeSheetFrom = (root, sheet) => {
      try {
        const current = getAdoptedSheets(root);
        if (current && current.includes(sheet)) {
          setAdoptedSheets(root, current.filter((s) => s !== sheet));
        }
      } catch (_) {}
    };
    const detachAllStyles = (bag) => {
      if (!bag) return;
      try {
        const sheet = bag.sheet;
        if (sheet) {
          const refs = bag.rootRefs;
          if (Array.isArray(refs)) {
            for (const ref of refs) {
              const r = ref && typeof ref.deref === "function" ? ref.deref() : null;
              if (r) removeSheetFrom(r, sheet);
            }
          }
        }
      } catch (_) {}
      bag.rootRefs = null;
    };
    const cleanupFind = () => {
      const bag = globalThis[FIND_STATE_KEY];
      try {
        if (typeof CSS !== "undefined" && CSS.highlights) {
          CSS.highlights.delete("orbe-find-all");
          CSS.highlights.delete("orbe-find-current");
        }
      } catch (_) {}
      detachAllStyles(bag);
      if (bag) {
        bag.sheet = null;
        bag.find = null;
      }
    };
    """

  static let clearScript = """
    \(cleanupHelper)
    cleanupFind();
    """

  private static let coreHelpers = """
    \(cleanupHelper)
    const _nodeType = Object.getOwnPropertyDescriptor(Node.prototype, "nodeType").get;
    const _childNodes = Object.getOwnPropertyDescriptor(Node.prototype, "childNodes").get;
    const _parentNode = Object.getOwnPropertyDescriptor(Node.prototype, "parentNode").get;
    const _parentElement = Object.getOwnPropertyDescriptor(Node.prototype, "parentElement").get;
    const _nextSibling = Object.getOwnPropertyDescriptor(Node.prototype, "nextSibling").get;
    const _nodeValue = Object.getOwnPropertyDescriptor(Node.prototype, "nodeValue").get;
    const _isConnected = Object.getOwnPropertyDescriptor(Node.prototype, "isConnected").get;
    const _getRootNode = Node.prototype.getRootNode;
    const _compareDocPos = Node.prototype.compareDocumentPosition;
    const _localName = Object.getOwnPropertyDescriptor(Element.prototype, "localName").get;
    const _tagName = Object.getOwnPropertyDescriptor(Element.prototype, "tagName").get;
    const _namespaceURI = Object.getOwnPropertyDescriptor(Element.prototype, "namespaceURI").get;
    const _shadowRoot = Object.getOwnPropertyDescriptor(Element.prototype, "shadowRoot").get;
    const _elemAssignedSlot = Object.getOwnPropertyDescriptor(Element.prototype, "assignedSlot")?.get;
    const _textAssignedSlot = Object.getOwnPropertyDescriptor(Text.prototype, "assignedSlot")?.get;
    const _htmlHidden = Object.getOwnPropertyDescriptor(HTMLElement.prototype, "hidden").get;
    const _detailsOpen = typeof HTMLDetailsElement !== "undefined"
      ? Object.getOwnPropertyDescriptor(HTMLDetailsElement.prototype, "open")?.get : null;
    const _slotAssignedNodes = typeof HTMLSlotElement !== "undefined"
      ? HTMLSlotElement.prototype.assignedNodes : null;
    const _shadowHost = typeof ShadowRoot !== "undefined"
      ? Object.getOwnPropertyDescriptor(ShadowRoot.prototype, "host")?.get : null;
    const _docBody = Object.getOwnPropertyDescriptor(Document.prototype, "body").get;
    const _docElem = Object.getOwnPropertyDescriptor(Document.prototype, "documentElement").get;
    const _docCreateRange = Document.prototype.createRange;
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
    const elemName = (el) => {
      const local = _localName.call(el);
      if (local) return local;
      const tag = _tagName.call(el);
      return tag ? tag.toLowerCase() : "";
    };
    const ensurePageHideCleanup = () => {
      const bag = getFindBag();
      if (bag.pageHideBound) return;
      bag.pageHideBound = true;
      try {
        window.addEventListener("pagehide", () => { cleanupFind(); });
      } catch (_) {}
    };
    const syncStyles = (ranges) => {
      try {
        const bag = getFindBag();
        if (ranges.length === 0) {
          detachAllStyles(bag);
          return;
        }
        const needed = new Set();
        for (let i = 0; i < ranges.length; i++) {
          const root = _getRootNode ? _getRootNode.call(ranges[i].startContainer) : document;
          if (root instanceof Document
            || (typeof ShadowRoot !== "undefined" && root instanceof ShadowRoot)) {
            needed.add(root);
          }
        }
        if (needed.size === 0) {
          detachAllStyles(bag);
          return;
        }
        if (!bag.sheet) {
          const sheet = new CSSStyleSheet();
          sheet.replaceSync(STYLE_CSS);
          bag.sheet = sheet;
        }
        const sheet = bag.sheet;
        const prevRefs = Array.isArray(bag.rootRefs) ? bag.rootRefs : [];
        const kept = new Set();
        const nextRefs = [];
        for (const ref of prevRefs) {
          const r = ref && typeof ref.deref === "function" ? ref.deref() : null;
          if (!r) continue;
          if (needed.has(r)) {
            const current = getAdoptedSheets(r);
            if (current && !current.includes(sheet)) {
              setAdoptedSheets(r, [...current, sheet]);
            }
            kept.add(r);
            nextRefs.push(ref);
          } else {
            removeSheetFrom(r, sheet);
          }
        }
        for (const r of needed) {
          if (kept.has(r)) continue;
          const current = getAdoptedSheets(r);
          if (current) {
            if (!current.includes(sheet)) {
              setAdoptedSheets(r, [...current, sheet]);
            }
            nextRefs.push(new WeakRef(r));
          }
        }
        bag.rootRefs = nextRefs.length > 0 ? nextRefs : null;
      } catch (_) {}
    };
    \(matchingHelpers)
    const composedParent = (node) => {
      if (!node) return null;
      const slot = node instanceof Element
        ? (_elemAssignedSlot ? _elemAssignedSlot.call(node) : null)
        : (node instanceof Text && _textAssignedSlot ? _textAssignedSlot.call(node) : null);
      if (slot) return slot;
      const parent = _parentNode.call(node);
      if (!parent) return null;
      if (typeof ShadowRoot !== "undefined" && parent instanceof ShadowRoot && _shadowHost) {
        const host = _shadowHost.call(parent);
        if (host) return host;
      }
      return parent;
    };
    const scrollRangeIntoView = (range) => {
      try {
        let rect = range.getBoundingClientRect();
        if (rect.width === 0 && rect.height === 0) return;
        const body = _docBody.call(document);
        const docEl = _docElem.call(document);
        let node = _nodeType.call(range.startContainer) === Node.ELEMENT_NODE
          ? range.startContainer : composedParent(range.startContainer);
        while (node && node !== body && node !== docEl && node !== document) {
          if (_nodeType.call(node) === Node.ELEMENT_NODE) {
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
        if (typeof CSS === "undefined" || !CSS.highlights || typeof Highlight === "undefined") {
          detachAllStyles(getFindBag());
          return;
        }
        syncStyles(ranges);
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
    getFindBag().find = { query: String(query || ""), ranges, currentIndex, truncated };
    paintHighlights(ranges, currentIndex);
    if (ranges.length > 0) scrollRangeIntoView(ranges[currentIndex]);
    return { total: ranges.length, currentIndex, truncated, origin: currentOrigin };
    """

  static let stepScript = """
    const currentOrigin = typeof window.origin === "string" ? window.origin : "null";
    \(coreHelpers)
    ensurePageHideCleanup();
    const bag = getFindBag();
    let state = bag.find;
    const targetQuery = String(query || "");
    const needsRebuild = !state || state.query !== targetQuery
      || state.ranges.length === 0
      || state.ranges.some((r) => !_isConnected.call(r.startContainer)
        || !_isConnected.call(r.endContainer) || r.collapsed);
    if (needsRebuild) {
      const { ranges, truncated } = findInGroups(targetQuery, Number(limit || 2000));
      state = { query: targetQuery, ranges, currentIndex: 0, truncated };
    } else if (state.ranges.length > 0) {
      const step = Number(delta || 1);
      const len = state.ranges.length;
      state.currentIndex = ((state.currentIndex + step) % len + len) % len;
    }
    bag.find = state;
    paintHighlights(state.ranges, state.currentIndex);
    if (state.ranges.length > 0) scrollRangeIntoView(state.ranges[state.currentIndex]);
    return {
      total: state.ranges.length, currentIndex: state.currentIndex,
      truncated: state.truncated, origin: currentOrigin
    };
    """
}
