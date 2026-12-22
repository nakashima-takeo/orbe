// 検索——見えている字から一致を探し、強調する。ブロックをまたぐ一致は数えない。
const OrbeFind = (() => {
  "use strict";

  const ALL = "orbe-find";
  const CURRENT = "orbe-find-current";

  const INLINE = new Set(
    (
      "a abbr b bdi bdo cite code del dfn em i ins kbd mark picture q rp rt ruby s samp small span " +
      "strike strong sub sup time tt u var wbr"
    ).split(" "));

  let needle = "";
  let limit = 0;
  let matches = [];
  // 現在の一致の番号（無ければ -1）。
  let current = -1;

  // 続いた字の列ごとに `take(text, nodes)` を呼ぶ。`text` の空白文字は字数を変えずに半角空白に揃え、`nodes` は字の出どころ。
  function runs(take) {
    let text = "";
    let nodes = [];
    const flush = () => {
      if (text !== "") take(text, nodes);
      text = "";
      nodes = [];
    };
    const visit = (node) => {
      if (node.nodeType === Node.TEXT_NODE) {
        nodes.push({ node, start: text.length });
        text += node.data.replace(/\s/g, " ");
        return;
      }
      if (node.localName === "img" || OrbePosition.isFolded(node)) return;
      const isInline = INLINE.has(node.localName);
      if (!isInline) flush();
      for (const child of node.childNodes) visit(child);
      if (!isInline) flush();
    };
    visit(OrbeView.main);
  }

  function search() {
    matches = [];
    if (needle === "") return;
    const pattern = new RegExp(needle.replace(/[\\^$.*+?()[\]{}|/]/g, "\\$&"), "giu");
    runs((text, nodes) => {
      if (matches.length >= limit) return;
      // 一致は前から順に出るので、出どころも前から順に送る。
      let from = 0;
      const at = (index) => {
        while (from + 1 < nodes.length && nodes[from + 1].start <= index) from += 1;
        return { node: nodes[from].node, offset: index - nodes[from].start };
      };
      for (const found of text.matchAll(pattern)) {
        const start = at(found.index);
        const last = at(found.index + found[0].length - 1);
        matches.push(
          new StaticRange({
            startContainer: start.node,
            startOffset: start.offset,
            endContainer: last.node,
            endOffset: last.offset + 1,
          }));
        if (matches.length >= limit) return;
      }
    });
  }

  // 強調を塗り直し、件数を知らせる。
  function highlight() {
    const others = new Highlight();
    matches.forEach((match, index) => {
      if (index !== current) others.add(match);
    });
    CSS.highlights.set(ALL, others);
    if (current < 0) CSS.highlights.delete(CURRENT);
    else CSS.highlights.set(CURRENT, new Highlight(matches[current]));
    OrbeView.send("found", {
      text: needle,
      total: matches.length,
      current: current < 0 ? null : current + 1,
    });
  }

  function live(match) {
    const range = document.createRange();
    range.setStart(match.startContainer, match.startOffset);
    range.setEnd(match.endContainer, match.endOffset);
    return range;
  }

  // 画面の上端以降に見えている最初の一致（無ければ一致の数）。
  function firstVisible() {
    let low = 0;
    let high = matches.length;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (OrbePosition.box(live(matches[middle])).bottom > OrbePosition.viewTop()) high = middle;
      else low = middle + 1;
    }
    return low;
  }

  // 現在の一致を見せる。縦に見えていなければ中央へ、横に隠れていれば横だけ寄せる。
  function reveal() {
    const range = live(matches[current]);
    for (let node = range.startContainer.parentElement; node; node = node.parentElement) {
      if (node.scrollWidth <= node.clientWidth || node === OrbeView.scroller) continue;
      const inner = range.getBoundingClientRect();
      const outer = node.getBoundingClientRect();
      if (inner.left < outer.left) node.scrollLeft += inner.left - outer.left;
      else if (inner.right > outer.right) node.scrollLeft += inner.right - outer.right;
    }
    const { top, bottom } = OrbePosition.box(range);
    const height = OrbeView.scroller.clientHeight;
    const view = OrbePosition.viewTop();
    if (top >= view && bottom <= view + height) return;
    OrbePosition.scrollTo((top + bottom - height) / 2);
    OrbePosition.report();
  }

  // 検索語の一致を探し、画面の上端以降の最初の一致を選んで見せる。
  function find({ number, text, maximum }) {
    if (number !== OrbeView.shown.number) return;
    needle = text;
    limit = maximum;
    search();
    current = matches.length === 0 ? -1 : firstVisible() % matches.length;
    highlight();
    if (current >= 0) reveal();
  }

  // 検索語 `text` の一致を、画面を動かさずに探し直す。選んでいる字か、前の現在の一致と重なる一致を現在の一致とする。
  function refresh(text = needle, maximum = limit) {
    const marks = [matches[current], getSelection().rangeCount > 0 && getSelection().getRangeAt(0)];
    needle = text;
    limit = maximum;
    search();
    current = matches.findIndex((match) =>
      marks.some(
        (mark) =>
          mark &&
          mark.startContainer === match.startContainer &&
          mark.startOffset === match.startOffset));
    highlight();
  }

  // 字は同じまま、字の置かれたノードが替わった。
  function rebind() {
    const index = current;
    search();
    current = index;
    highlight();
  }

  // 検索語を置く（画面は動かさない）。
  function mark({ number, text, maximum }) {
    if (number === OrbeView.shown.number) refresh(text, maximum);
  }

  // 次・前の一致へ移る（端では反対の端へ回る）。
  function step({ number, isForward }) {
    if (number !== OrbeView.shown.number) return;
    const count = matches.length;
    if (count === 0) return;
    if (current >= 0) current = (current + (isForward ? 1 : count - 1)) % count;
    else current = isForward ? firstVisible() % count : (firstVisible() + count - 1) % count;
    highlight();
    reveal();
  }

  function clear() {
    needle = "";
    matches = [];
    current = -1;
    CSS.highlights.delete(ALL);
    CSS.highlights.delete(CURRENT);
  }

  return { find, mark, step, refresh, rebind, clear };
})();
