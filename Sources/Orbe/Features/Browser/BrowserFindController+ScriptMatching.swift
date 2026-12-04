import Foundation

/// `BrowserFindController` の隔離ワールド検索スクリプトにおける反復 DOM 走査・空白折畳み・1 パス Range 解決。
extension BrowserFindController {
  static let matchingHelpers = """
    const walkDOM = (onGroup, shouldStop) => {
      const root = _docBody.call(document) || _docElem.call(document);
      if (!root) return;
      let current = [];
      let currentRoot = null;
      const flush = () => {
        if (current.length > 0) {
          const group = current;
          current = [];
          currentRoot = null;
          onGroup(group);
        } else {
          currentRoot = null;
        }
      };
      const hasInterveningContent = (prev, next) => {
        if (!prev || !next || _parentNode.call(prev) !== _parentNode.call(next)) return true;
        let sib = _nextSibling.call(prev);
        while (sib && sib !== next) {
          const sibType = _nodeType.call(sib);
          if (sibType === Node.ELEMENT_NODE) return true;
          if (sibType === Node.TEXT_NODE) {
            const sibVal = _nodeValue.call(sib);
            if (sibVal && /[^\\t\\n\\f\\r ]/.test(sibVal)) return true;
          }
          sib = _nextSibling.call(sib);
        }
        return sib !== next;
      };
      const pushSegment = (node, start, end, ws, nodeRoot) => {
        if (end <= start || shouldStop()) return;
        if (current.length > 0) {
          const prev = current[current.length - 1];
          if (currentRoot !== nodeRoot) {
            flush();
          } else if (prev.node === node) {
            if (start < prev.end) flush();
          } else if (!(_compareDocPos.call(prev.node, node) & Node.DOCUMENT_POSITION_FOLLOWING)) {
            flush();
          }
          if (shouldStop()) return;
        }
        currentRoot = nodeRoot;
        current.push({ node, start, end, ws });
      };
      const pushText = (node, ws) => {
        const val = _nodeValue.call(node);
        if (!val || val.length === 0) return;
        const nodeRoot = _getRootNode ? _getRootNode.call(node) : document;
        if (ws === "pre-line") {
          let segStart = 0;
          for (let i = 0; i < val.length; i++) {
            const c = val.charCodeAt(i);
            if (c === 10 || c === 13) {
              pushSegment(node, segStart, i, ws, nodeRoot);
              flush();
              if (shouldStop()) return;
              if (c === 13 && i + 1 < val.length && val.charCodeAt(i + 1) === 10) i++;
              segStart = i + 1;
            }
          }
          pushSegment(node, segStart, val.length, ws, nodeRoot);
          return;
        }
        pushSegment(node, 0, val.length, ws, nodeRoot);
      };
      const stack = [{ node: root, visible: true, ws: "normal" }];
      const pushFlush = () => {
        if (stack[stack.length - 1] !== null) stack.push(null);
      };
      const pushChildren = (list, visible, ws) => {
        for (let i = list.length - 1; i >= 0; i--) {
          stack.push({ node: list[i], visible, ws });
        }
      };
      while (stack.length > 0 && !shouldStop()) {
        const entry = stack.pop();
        if (entry === null) {
          flush();
          continue;
        }
        const { node, visible, ws } = entry;
        if (!node) continue;
        const nt = _nodeType.call(node);
        if (nt === Node.TEXT_NODE) {
          if (visible) pushText(node, ws);
          continue;
        }
        if (nt !== Node.ELEMENT_NODE) continue;
        const tag = elemName(node);
        if (SKIP_TAGS.has(tag)) continue;
        let cs = null;
        try { cs = getComputedStyle(node); } catch (_) {}
        const parentEl = _parentElement.call(node);
        const isOuterSVG = tag === "svg"
          && (!parentEl || _namespaceURI.call(parentEl) !== "http://www.w3.org/2000/svg");
        const isHiddenAttr = (node instanceof HTMLElement) && _htmlHidden.call(node);
        if (isHiddenAttr || (cs && (cs.display === "none"
          || (cs.contentVisibility === "hidden"
            && (isOuterSVG || !NON_CV_HIDDEN_DISPLAYS.has(cs.display)))))) continue;
        const nextVisible = cs ? cs.visibility === "visible" : visible;
        const nextWS = (cs && cs.whiteSpace) || ws;
        if (tag === "br" || tag === "hr") {
          flush();
          continue;
        }
        const block = cs ? !INLINE_DISPLAYS.has(cs.display) : true;
        if (block) {
          flush();
          if (shouldStop()) break;
        }
        if (node instanceof HTMLDetailsElement && _detailsOpen && !_detailsOpen.call(node)) {
          if (block) pushFlush();
          const kids = _childNodes.call(node);
          for (let i = 0; i < kids.length; i++) {
            if (_nodeType.call(kids[i]) === Node.ELEMENT_NODE && elemName(kids[i]) === "summary") {
              stack.push({ node: kids[i], visible: nextVisible, ws: nextWS });
              break;
            }
          }
          continue;
        }
        const sr = _shadowRoot.call(node);
        if (sr) {
          flush();
          if (shouldStop()) break;
          pushFlush();
          pushChildren(_childNodes.call(sr), nextVisible, nextWS);
          continue;
        }
        if (node instanceof HTMLSlotElement && _slotAssignedNodes) {
          const assigned = _slotAssignedNodes.call(node, { flatten: false });
          if (assigned.length > 0) {
            flush();
            if (shouldStop()) break;
            pushFlush();
            for (let i = assigned.length - 1; i >= 0; i--) {
              stack.push({ node: assigned[i], visible: nextVisible, ws: nextWS });
              if (i > 0 && hasInterveningContent(assigned[i - 1], assigned[i])) {
                pushFlush();
              }
            }
          } else {
            if (block) pushFlush();
            pushChildren(_childNodes.call(node), nextVisible, nextWS);
          }
          continue;
        }
        if (block) pushFlush();
        pushChildren(_childNodes.call(node), nextVisible, nextWS);
      }
      if (!shouldStop()) flush();
    };
    const isPreserveWS = (ws) => ws === "pre" || ws === "pre-wrap" || ws === "break-spaces";
    const isASCIIWSCode = (c) => c === 32 || c === 9 || c === 10 || c === 12 || c === 13;
    const buildGroupText = (items) => {
      const parts = [];
      let pendingSpace = false;
      let hasContent = false;
      let hasPreserve = false;
      for (let idx = 0; idx < items.length; idx++) {
        const item = items[idx];
        const rawFull = _nodeValue.call(item.node) || "";
        const raw = (item.start === 0 && item.end === rawFull.length)
          ? rawFull : rawFull.slice(item.start, item.end);
        if (!raw) continue;
        if (isPreserveWS(item.ws)) {
          hasPreserve = true;
          if (pendingSpace) { parts.push(" "); pendingSpace = false; }
          parts.push(raw.toLowerCase());
          hasContent = true;
        } else {
          const low = raw.toLowerCase();
          const startsWS = isASCIIWSCode(low.charCodeAt(0));
          const endsWS = isASCIIWSCode(low.charCodeAt(low.length - 1));
          const collapsed = low.replace(/[ \\t\\n\\f\\r]+/g, " ");
          if (collapsed === " ") {
            if (hasContent) pendingSpace = true;
          } else {
            const inner = collapsed.slice(
              startsWS ? 1 : 0, endsWS ? collapsed.length - 1 : collapsed.length);
            if (hasContent && (pendingSpace || startsWS)) parts.push(" ");
            pendingSpace = endsWS;
            parts.push(inner);
            hasContent = true;
          }
        }
      }
      return { text: parts.length === 1 ? parts[0] : parts.join(""), hasPreserve };
    };
    const resolveMatchRanges = (items, spans, outRanges) => {
      let si = 0;
      let needEnd = false;
      let curStartNode = null;
      let curStartOff = 0;
      let pos = 0;
      let hasContent = false;
      let wsStartNode = null;
      let wsStartOff = 0;
      let wsEndNode = null;
      let wsEndOff = 0;
      const emitRange = (endNode, endOff) => {
        const range = _docCreateRange.call(document);
        range.setStart(curStartNode, curStartOff);
        range.setEnd(endNode, endOff);
        outRanges.push(range);
        needEnd = false;
        si++;
      };
      const flushWS = () => {
        if (wsStartNode === null) return;
        if (si < spans.length) {
          if (!needEnd && spans[si][0] === pos) {
            curStartNode = wsStartNode;
            curStartOff = wsStartOff;
            needEnd = true;
          }
          if (needEnd && spans[si][1] === pos) {
            emitRange(wsEndNode, wsEndOff);
          }
        }
        wsStartNode = null;
        pos++;
      };
      const consumeSpan = (node, sliceStart, raw) => {
        const low = raw.toLowerCase();
        const spanEnd = pos + low.length;
        if (si >= spans.length || (needEnd ? spans[si][1] : spans[si][0]) >= spanEnd) {
          pos = spanEnd;
          return;
        }
        if (low.length === raw.length) {
          while (si < spans.length) {
            if (!needEnd) {
              const target = spans[si][0];
              if (target >= spanEnd) break;
              curStartNode = node;
              curStartOff = sliceStart + (target - pos);
              needEnd = true;
            }
            const targetEnd = spans[si][1];
            if (targetEnd >= spanEnd) break;
            emitRange(node, sliceStart + (targetEnd - pos) + 1);
          }
          pos = spanEnd;
          return;
        }
        let curPos = pos;
        for (let i = 0; i < raw.length && si < spans.length; i++) {
          const code = raw.charCodeAt(i);
          const step = (code >= 0xD800 && code <= 0xDBFF && i + 1 < raw.length
            && raw.charCodeAt(i + 1) >= 0xDC00 && raw.charCodeAt(i + 1) <= 0xDFFF) ? 2 : 1;
          const chunk = step === 2 ? raw.slice(i, i + 2) : raw[i];
          const chunkEnd = curPos + chunk.toLowerCase().length;
          while (si < spans.length) {
            if (!needEnd) {
              const target = spans[si][0];
              if (target >= chunkEnd) break;
              curStartNode = node;
              curStartOff = sliceStart + i;
              needEnd = true;
            }
            const targetEnd = spans[si][1];
            if (targetEnd >= chunkEnd) break;
            emitRange(node, sliceStart + i + step);
          }
          curPos = chunkEnd;
          if (step === 2) i++;
        }
        pos = spanEnd;
      };
      for (let idx = 0; idx < items.length && si < spans.length; idx++) {
        const item = items[idx];
        const rawFull = _nodeValue.call(item.node) || "";
        const raw = (item.start === 0 && item.end === rawFull.length)
          ? rawFull : rawFull.slice(item.start, item.end);
        if (!raw) continue;
        if (isPreserveWS(item.ws)) {
          flushWS();
          if (si >= spans.length) break;
          consumeSpan(item.node, item.start, raw);
          hasContent = true;
          continue;
        }
        let i = 0;
        while (i < raw.length && si < spans.length) {
          if (isASCIIWSCode(raw.charCodeAt(i))) {
            const runStart = i;
            while (i < raw.length && isASCIIWSCode(raw.charCodeAt(i))) i++;
            if (hasContent) {
              if (wsStartNode === null) {
                wsStartNode = item.node;
                wsStartOff = item.start + runStart;
              }
              wsEndNode = item.node;
              wsEndOff = item.start + i;
            }
          } else {
            const runStart = i;
            while (i < raw.length && !isASCIIWSCode(raw.charCodeAt(i))) i++;
            flushWS();
            if (si >= spans.length) break;
            consumeSpan(item.node, item.start + runStart, raw.slice(runStart, i));
            hasContent = true;
          }
        }
      }
    };
    const findInGroups = (needle, limit) => {
      const rawNeedle = needle.toLowerCase();
      if (!rawNeedle) return { ranges: [], truncated: false };
      const collapsedNeedle = rawNeedle.replace(/[ \\t\\n\\f\\r]+/g, " ");
      const ranges = [];
      let truncated = false;
      const matchGroup = (items) => {
        if (truncated) return;
        const { text: lowerBuf, hasPreserve } = buildGroupText(items);
        const effNeedle = hasPreserve ? rawNeedle : collapsedNeedle;
        if (!effNeedle || lowerBuf.length < effNeedle.length) return;
        let found = lowerBuf.indexOf(effNeedle, 0);
        if (found === -1) return;
        const spans = [];
        let remaining = limit - ranges.length;
        while (found !== -1) {
          if (remaining <= 0) {
            truncated = true;
            break;
          }
          spans.push([found, found + effNeedle.length - 1]);
          remaining--;
          found = lowerBuf.indexOf(effNeedle, found + effNeedle.length);
        }
        if (spans.length > 0) {
          resolveMatchRanges(items, spans, ranges);
        }
      };
      walkDOM(matchGroup, () => truncated);
      return { ranges, truncated };
    };
    """
}
