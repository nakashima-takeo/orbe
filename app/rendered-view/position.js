// 読んでいる所——画面の上端に見えている字の、元の本文での位置。元の本文の位置は、本文の頭からのバイト数で比べる。
const OrbePosition = (() => {
  "use strict";

  // 元の本文の範囲を持つ、縦に並んだ区画の列。
  let sections = null;
  // 最後に読んでいた所（人がスクロールした・Orbe が合わせた）。
  let current = null;
  // Orbe が置いたスクロール位置。この位置で届くスクロールの知らせは、人の操作によるものではない。
  let placed = null;

  const viewTop = () => OrbeView.scroller.scrollTop;

  const offset = (line, column) => {
    const { lines } = OrbeView.shown;
    return lines[Math.min(line, lines.length) - 1] + column - 1;
  };

  function point(at) {
    const { lines } = OrbeView.shown;
    const line = lastIndex(lines, (start) => start <= at) + 1;
    return { line, column: at - lines[line - 1] + 1 };
  }

  // 先頭側だけ `holds` が成り立つ列の、成り立つ最後の番号（無ければ -1）。
  function lastIndex(list, holds) {
    let low = 0;
    let high = list.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (holds(list[middle])) low = middle + 1;
      else high = middle;
    }
    return low - 1;
  }

  // 縦の範囲（ページの座標）。
  function box(target) {
    const { top, bottom } = target.getBoundingClientRect();
    return { top: top + viewTop(), bottom: bottom + viewTop() };
  }

  // 閉じた折りたたみの中などで、見えていないか。
  const isHidden = (node) =>
    !(node.nodeType === Node.ELEMENT_NODE ? node : node.parentElement).checkVisibility();

  // 元の本文の範囲 `start`〜`end` が出ている、並んだノード `first`〜`last`。
  class Section {
    constructor(first, last, start, end) {
      Object.assign(this, { first, last, start, end });
      // コードブロックなら、始まりの行。
      this.codeLine = null;
    }

    get box() {
      if (this.first === this.last && this.first.nodeType === Node.ELEMENT_NODE) {
        return box(this.first);
      }
      const range = document.createRange();
      range.setStartBefore(this.first);
      range.setEndAfter(this.last);
      return box(range);
    }

    // 中の字のノードの列と、字の数。字で測らない区画（表の行・画像・線）の字の数は 0。
    texts() {
      const nodes = [];
      let count = 0;
      if (this.first.localName === "tr") return { nodes, count };
      let isBlank = true;
      const add = (node) => {
        nodes.push({ node, start: count });
        count += node.length;
        isBlank &&= node.data.trim() === "";
      };
      for (let node = this.first; ; node = node.nextSibling) {
        if (node.nodeType === Node.TEXT_NODE) add(node);
        const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) add(walker.currentNode);
        if (node === this.last) break;
      }
      return { nodes, count: isBlank ? 0 : count };
    }
  }

  // 字 `index` の縦の範囲。折り返しで消えた空白は、次の字で測る。
  function character(texts, index) {
    const range = document.createRange();
    for (let at = index; at < texts.count; at += 1) {
      const { node, start } = texts.nodes[lastIndex(texts.nodes, (text) => text.start <= at)];
      range.setStart(node, at - start);
      range.setEnd(node, at - start + 1);
      const [rect] = range.getClientRects();
      if (rect && rect.height > 0) {
        return { top: rect.top + viewTop(), bottom: rect.bottom + viewTop() };
      }
    }
    return null;
  }

  // 最初に `holds` が成り立つ字の番号（無ければ字の数）。
  function firstCharacter(texts, holds) {
    let low = 0;
    let high = texts.count;
    while (low < high) {
      const middle = (low + high) >> 1;
      const found = character(texts, middle);
      if (found === null || holds(found)) high = middle;
      else low = middle + 1;
    }
    return low;
  }

  // 範囲は、見えていない区画も並べて決める。見えている区画だけで決めると、折りたたみを開閉するたびに、同じ位置が別の所を指す。
  function collect() {
    const ranges = new Map();
    const holders = new Set();
    const codes = new Map();
    for (const block of OrbeView.shown.blocks) {
      for (const { element, range } of block.ranges) {
        ranges.set(element, range);
        for (let node = element.parentNode; node && node !== OrbeView.main; ) {
          if (holders.has(node)) break;
          holders.add(node);
          node = node.parentNode;
        }
      }
      for (const { element, line } of block.codes) codes.set(element.parentNode, line);
    }
    const found = [];
    const add = (first, last, start, end) => {
      const section = new Section(first, last, start, end);
      found.push(section);
      return section;
    };
    const visit = (node, isWithin) => {
      if (node.nodeType !== Node.ELEMENT_NODE) return;
      const range = ranges.get(node);
      // 折りたたみは、見出しと、畳まれる中身を別の区画にする。
      if (!range && !holders.has(node) && node.localName !== "details") {
        // 行番号の無い生の HTML。範囲は後で割り当てる。
        if (!isWithin) add(node, node, null, null);
        return;
      }
      if (range) {
        const start = offset(range[0], range[1]);
        const end = Math.max(start, offset(range[2], range[3]) + 1);
        if (node.localName === "tr" || !holders.has(node)) {
          const section = add(node, node, start, end);
          if (codes.has(node)) section.codeLine = codes.get(node);
          return;
        }
        // 子のブロックより前に、自分の字を持つ（入れ子のリストの項目など）。
        const children = [...node.childNodes];
        const inner = children.findIndex((child) => ranges.has(child) || holders.has(child));
        const own = children.slice(0, inner).filter((child) => child.textContent.trim() !== "");
        const next = ranges.get(children[inner]);
        if (own.length > 0) {
          add(own[0], own.at(-1), start, next ? offset(next[0], next[1]) : end);
        }
      }
      for (const child of node.childNodes) visit(child, isWithin || Boolean(range));
    };
    for (const node of OrbeView.main.childNodes) visit(node, false);

    let before = 0;
    let unknown = [];
    // 行番号の無い、続いた区画に、`before`〜`end` を中身の長さに比例して分ける。
    const divide = (end) => {
      const from = before;
      const lengths = unknown.map(({ first }) => first.outerHTML.length);
      const total = lengths.reduce((sum, length) => sum + length, 0);
      let passed = 0;
      unknown.forEach((section, index) => {
        passed += lengths[index];
        section.start = before;
        section.end = from + Math.floor(((end - from) * passed) / total);
        before = section.end;
      });
      unknown = [];
    };
    for (const section of found) {
      if (section.start === null) {
        unknown.push(section);
        continue;
      }
      section.start = Math.max(section.start, before);
      section.end = Math.max(section.end, section.start);
      divide(section.start);
      before = section.end;
    }
    divide(Math.max(before, OrbeView.shown.lines.at(-1)));

    const visible = [];
    for (const section of found) {
      if (isHidden(section.first)) {
        // 畳まれた中身の範囲は、見えている見出しが受け持つ。
        const last = visible.at(-1);
        if (last?.first.localName === "summary") last.end = section.end;
        continue;
      }
      const { top, bottom } = section.box;
      if (bottom > top) visible.push(section);
    }
    return visible;
  }

  const all = () => (sections ??= collect());

  // コードブロックの中身の最初の行。囲みの行の分だけ、始まりの行より下。
  function firstCodeLine(section, texts) {
    const text = texts.nodes.map(({ node }) => node.data).join("");
    const count = text.split("\n").length - (text.endsWith("\n") ? 1 : 0);
    const written = point(section.end - 1).line - section.codeLine + 1;
    return { text, line: section.codeLine + (written > count ? 1 : 0) };
  }

  // 元の本文の位置 `at` が出ている高さ。
  function top(at) {
    const list = all();
    const index = lastIndex(list, (section) => section.start <= at);
    if (index < 0 || at === list[0].start) return 0;
    let section = list[index];
    if (at >= section.end && section.end > section.start && index + 1 < list.length) {
      section = list[index + 1];
      return section.box.top;
    }
    const texts = section.texts();
    const length = Math.max(1, section.end - section.start);
    const share = Math.min(1, (at - section.start) / length);
    if (!texts.count) {
      const { top, bottom } = section.box;
      return top + share * (bottom - top);
    }
    if (section.codeLine !== null) {
      const code = firstCodeLine(section, texts);
      let from = 0;
      for (let line = code.line; line < point(at).line; line += 1) {
        const next = code.text.indexOf("\n", from) + 1;
        if (next <= 0 || next >= texts.count) break;
        from = next;
      }
      return character(texts, from)?.top ?? section.box.top;
    }
    const charIndex = Math.min(texts.count - 1, Math.floor(share * texts.count));
    return character(texts, charIndex)?.top ?? section.box.top;
  }

  // 画面の上端に見えている字の、元の本文の位置。字の行の中ほどの字で測る——元の本文との行き来で数文字ずれても、同じ行に戻る。
  function measure() {
    const y = viewTop();
    const list = all();
    if (y <= 0 || list.length === 0) return 0;
    const index = lastIndex(list, (section) => section.box.bottom <= y + 0.5) + 1;
    if (index >= list.length) return list.at(-1).end;
    const section = list[index];
    const { top, bottom } = section.box;
    if (top >= y) return section.start;
    // 閉じた折りたたみの見出しは、畳まれた中身の範囲も持つ。途中の位置を返すと、戻ったときに折りたたみが開く。
    if (section.first.localName === "summary") return section.start;
    const length = section.end - section.start;
    const texts = section.texts();
    if (!texts.count) {
      return section.start + Math.floor(((y - top) / (bottom - top)) * length);
    }
    const first = Math.min(
      texts.count - 1, firstCharacter(texts, (found) => found.bottom > y + 0.5));
    if (section.codeLine !== null) {
      const code = firstCodeLine(section, texts);
      const line = code.line + code.text.slice(0, first).split("\n").length - 1;
      return Math.min(section.end, Math.max(section.start, offset(line, 1)));
    }
    const line = character(texts, first);
    const after = line ? firstCharacter(texts, (found) => found.top >= line.bottom - 1) : first;
    const middle = Math.max(first, (first + after - 1) >> 1);
    return section.start + Math.floor((middle / texts.count) * length);
  }

  function scrollTo(y) {
    if (Math.abs(viewTop() - y) >= 1) OrbeView.scroller.scrollTop = y;
    placed = viewTop();
  }

  // 位置 {line, column, shift} を上端に置く。`unfolds` なら、閉じた折りたたみの中の位置は開いて見せる。
  function place(next, unfolds) {
    current = next;
    const at = offset(next.line, next.column);
    if (unfolds) unfold(at);
    scrollTo(top(at) + next.shift);
  }

  // 位置 `at` を含む、閉じた折りたたみを開く。
  function unfold(at) {
    for (const block of OrbeView.shown.blocks) {
      for (const { element, range } of block.ranges) {
        if (offset(range[0], range[1]) <= at && offset(range[2], range[3]) >= at) open(element);
      }
    }
  }

  // `element` を包む、閉じた折りたたみを開く。
  function open(element) {
    let details = element.closest("details:not([open])");
    while (details) {
      details.open = true;
      invalidate();
      details = details.closest("details:not([open])");
    }
  }

  function report() {
    const at = measure();
    current = { ...point(at), shift: viewTop() - top(at) };
    OrbeView.send("place", { ...current, version: OrbeView.shown.version });
  }

  // 要素か、縦の範囲を返すもの（無ければ文書の先頭）を上端に置き、読んでいる所として知らせる。
  function reveal(element) {
    if (element) open(element);
    scrollTo(element ? box(element).top : 0);
    report();
  }

  const invalidate = () => (sections = null);

  function reset() {
    invalidate();
    current = null;
    placed = null;
  }

  document.addEventListener("scroll", () => {
    if (current === null || (placed !== null && Math.abs(viewTop() - placed) < 1)) return;
    placed = null;
    report();
  });

  // 幅と画像の大きさが変われば、同じ位置に合わせ直す。
  new ResizeObserver(() => {
    invalidate();
    if (current !== null) scrollTo(top(offset(current.line, current.column)) + current.shift);
  }).observe(OrbeView.main);

  return { place, reveal, report, scrollTo, invalidate, reset, box, isHidden, viewTop };
})();
