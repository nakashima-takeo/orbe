import Foundation

/// `BrowserFindController` の隔離ワールド検索スクリプトにおける HTML 空白折畳み・オフセット対応表・一致走査。
extension BrowserFindController {
  static let matchingHelpers = """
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
    const buildOffsetMap = (items) => {
      const sNode = [];
      const sOff = [];
      const eNode = [];
      const eOff = [];
      let hasContent = false;
      let wsStartNode = null;
      let wsStartOff = 0;
      let wsEndNode = null;
      let wsEndOff = 0;
      const flushWS = () => {
        if (wsStartNode !== null) {
          sNode.push(wsStartNode); sOff.push(wsStartOff);
          eNode.push(wsEndNode); eOff.push(wsEndOff);
          wsStartNode = null;
        }
      };
      const pushSpan = (node, sliceStart, raw) => {
        const low = raw.toLowerCase();
        if (low.length === raw.length) {
          for (let i = 0; i < raw.length; i++) {
            sNode.push(node); sOff.push(sliceStart + i);
            eNode.push(node); eOff.push(sliceStart + i + 1);
          }
          return;
        }
        for (let i = 0; i < raw.length; i++) {
          const code = raw.charCodeAt(i);
          const step = (code >= 0xD800 && code <= 0xDBFF && i + 1 < raw.length
            && raw.charCodeAt(i + 1) >= 0xDC00 && raw.charCodeAt(i + 1) <= 0xDFFF) ? 2 : 1;
          const chunk = step === 2 ? raw.slice(i, i + 2) : raw[i];
          const lowChunk = chunk.toLowerCase();
          for (let j = 0; j < lowChunk.length; j++) {
            sNode.push(node); sOff.push(sliceStart + i);
            eNode.push(node); eOff.push(sliceStart + i + step);
          }
          if (step === 2) i++;
        }
      };
      for (let idx = 0; idx < items.length; idx++) {
        const item = items[idx];
        const rawFull = _nodeValue.call(item.node) || "";
        const raw = (item.start === 0 && item.end === rawFull.length)
          ? rawFull : rawFull.slice(item.start, item.end);
        if (!raw) continue;
        if (isPreserveWS(item.ws)) {
          flushWS();
          pushSpan(item.node, item.start, raw);
          hasContent = true;
          continue;
        }
        let i = 0;
        while (i < raw.length) {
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
            pushSpan(item.node, item.start + runStart, raw.slice(runStart, i));
            hasContent = true;
          }
        }
      }
      return { sNode, sOff, eNode, eOff };
    };
    const findInGroups = (needle, limit) => {
      const rawNeedle = needle.toLowerCase();
      if (!rawNeedle) return { ranges: [], truncated: false };
      const collapsedNeedle = rawNeedle.replace(/[ \\t\\n\\f\\r]+/g, " ");
      const groups = collectGroups();
      const ranges = [];
      let truncated = false;
      for (const items of groups) {
        const { text: lowerBuf, hasPreserve } = buildGroupText(items);
        const effNeedle = hasPreserve ? rawNeedle : collapsedNeedle;
        if (!effNeedle || lowerBuf.length < effNeedle.length) continue;
        let found = lowerBuf.indexOf(effNeedle, 0);
        if (found === -1) continue;
        const map = buildOffsetMap(items);
        while (found !== -1) {
          if (ranges.length >= limit) {
            truncated = true;
            return { ranges, truncated };
          }
          const endIdx = found + effNeedle.length - 1;
          if (endIdx >= map.sNode.length) break;
          const range = _docCreateRange.call(document);
          range.setStart(map.sNode[found], map.sOff[found]);
          range.setEnd(map.eNode[endIdx], map.eOff[endIdx]);
          ranges.push(range);
          found = lowerBuf.indexOf(effNeedle, found + effNeedle.length);
        }
      }
      return { ranges, truncated };
    };
    """
}
