// 検索——見えている字から一致を探し、強調する。ブロックをまたぐ一致は数えない。
const OrbeFind = (() => {
  "use strict";

  const ALL = "orbe-find";
  const CURRENT = "orbe-find-current";

  let needle = "";
  let limit = 0;
  let matches = [];
  // 現在の一致の番号（無ければ -1）。
  let current = -1;

  // 続いた字の列ごとに `take(text, nodes)` を呼ぶ。`nodes` は字の出どころ。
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
        text += node.data;
        return;
      }
      if (node.localName === "img" || OrbePosition.isHidden(node)) return;
      const isInline = OrbeRebuild.INLINE.has(node.localName);
      if (!isInline) flush();
      for (const child of node.childNodes) visit(child);
      if (!isInline) flush();
    };
    visit(OrbeView.main);
  }

  // 名前 `name` の強調を `ranges` に替える。Safari 27.2 までの WebKit は、名前に別の `Highlight` を結び直しても外れた範囲を
  // 描き直さないので、先に中身を空にする。
  function paint(name, ranges) {
    CSS.highlights.get(name)?.clear();
    CSS.highlights.delete(name);
    if (ranges.length > 0) CSS.highlights.set(name, new Highlight(...ranges));
  }

  // 検索語の一致を集め、すべてに地を塗る。空白文字は、どの空白文字とも一致する。
  function search() {
    matches = [];
    if (needle !== "") collect();
    paint(ALL, matches);
  }

  function collect() {
    const literal = needle.replace(/[\\^$.*+?()[\]{}|/]/g, "\\$&");
    const pattern = new RegExp(literal.replace(/\s/g, "\\s"), "giu");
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

  // `index` 番目の一致を現在の一致とし（-1 なら無し）、件数を知らせる。現在の一致の地は不透明で、一致の地に重ねる。
  function select(index) {
    current = index;
    paint(CURRENT, current < 0 ? [] : [matches[current]]);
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
    select(matches.length === 0 ? -1 : firstVisible() % matches.length);
    if (current >= 0) reveal();
  }

  // 検索語 `text` の一致を、画面を動かさずに探し直す。範囲 `from`（省けば、前の現在の一致）と同じ所から始まる一致を
  // 現在の一致とする。
  function refresh(text = needle, maximum = limit, from = matches[current]) {
    needle = text;
    limit = maximum;
    search();
    select(
      matches.findIndex(
        (match) =>
          match.startContainer === from?.startContainer && match.startOffset === from.startOffset));
  }

  // 字は同じまま、字の置かれたノードが替わった。
  function rebind() {
    search();
    select(current);
  }

  // 検索語を置き、選んでいる字の一致を現在の一致とする（画面は動かさない）。
  function mark({ number, text, maximum }) {
    if (number !== OrbeView.shown.number) return;
    const selection = getSelection();
    refresh(text, maximum, selection.rangeCount > 0 ? selection.getRangeAt(0) : null);
  }

  // 次・前の一致へ移る（端では反対の端へ回る）。
  function step({ number, isForward }) {
    if (number !== OrbeView.shown.number) return;
    const count = matches.length;
    if (count === 0) return;
    if (current >= 0) select((current + (isForward ? 1 : count - 1)) % count);
    else select((firstVisible() + (isForward ? 0 : count - 1)) % count);
    reveal();
  }

  function clear() {
    needle = "";
    matches = [];
    current = -1;
    paint(ALL, []);
    paint(CURRENT, []);
  }

  return { find, mark, step, refresh, rebind, clear };
})();
