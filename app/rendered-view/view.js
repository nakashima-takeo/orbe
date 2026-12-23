// 整形した文書を描く側。中身の差し替え・コードの色・見出しへの移動・リンクのクリックとホバー・選択の知らせ・読めない画像の代替を
// 行う（位置は position.js、検索は find.js）。リンクを開くかなどの判断は Swift 側に置く。
const OrbeView = (() => {
  "use strict";

  const main = document.querySelector("main");
  const scroller = document.scrollingElement;
  const send = (kind, body) =>
    window.webkit.messageHandlers.orbe.postMessage({ kind, number: shown.number, ...body });

  // 見せている中身。
  const shown = { number: 0, blocks: [], lines: [0] };

  // 先頭と末尾で中身が同じブロックを残し、間だけを差し替える。残したブロックには、新しい行番号だけをコピーする。
  function replace(next) {
    const old = shown.blocks;
    const limit = Math.min(old.length, next.length);
    let head = 0;
    while (head < limit && old[head].key === next[head].key) head += 1;
    let tail = 0;
    while (
      tail < limit - head &&
      old[old.length - 1 - tail].key === next[next.length - 1 - tail].key
    ) {
      tail += 1;
    }
    const keep = (kept, fresh) => {
      kept.ranges.forEach((entry, index) => (entry.range = fresh.ranges[index].range));
      kept.codes.forEach((entry, index) => (entry.line = fresh.codes[index].line));
      return kept;
    };
    const following = tail > 0 ? old[old.length - tail].nodes[0] : null;
    for (const block of old.slice(head, old.length - tail)) {
      for (const node of block.nodes) node.remove();
    }
    const inserted = next.slice(head, next.length - tail);
    for (const block of inserted) {
      for (const node of block.nodes) main.insertBefore(node, following);
    }
    shown.blocks = [
      ...old.slice(0, head).map((block, index) => keep(block, next[index])),
      ...inserted,
      ...old
        .slice(old.length - tail)
        .map((block, index) => keep(block, next[next.length - tail + index])),
    ];
    OrbePosition.invalidate();
  }

  // コードブロックに色を付ける。`colors` は、コードブロックの始まりの行と、[始まり, 長さ, 役割] を並べた列の組。
  function paint(colors) {
    const spans = new Map(colors);
    for (const block of shown.blocks) {
      for (const code of block.codes) {
        const found = spans.get(code.line);
        if (code.painted || !found) continue;
        code.painted = true;
        const text = code.element.textContent;
        const parts = [];
        let end = 0;
        for (let index = 0; index < found.length; index += 3) {
          const [start, length, role] = found.slice(index, index + 3);
          if (start < end || start + length > text.length) continue;
          if (start > end) parts.push(text.slice(end, start));
          const span = document.createElement("span");
          span.className = `role-${role}`;
          span.textContent = text.slice(start, start + length);
          parts.push(span);
          end = start + length;
        }
        parts.push(text.slice(end));
        code.element.replaceChildren(...parts);
      }
    }
  }

  // 描いた内容が画面に載るまで待つ。窓が画面に無いとフレームが来ないので、上限を付ける。
  function painted() {
    const frames = new Promise((resolve) =>
      requestAnimationFrame(() => requestAnimationFrame(resolve)));
    return Promise.race([frames, new Promise((resolve) => setTimeout(resolve, 100))]);
  }

  // Swift が呼ぶ口。番号が今と違う呼び出しは、前に見せた文書へのものなので捨てる。

  // 中身を入れ、位置と検索の強調を合わせる。番号が替わっていれば、前の中身を残さない。
  async function show({ number, version, html, lines, colors, place, heading, text, maximum }) {
    const isFresh = number !== shown.number;
    if (isFresh) clear();
    shown.number = number;
    shown.version = version;
    shown.lines = lines;
    replace(OrbeRebuild.blocks(html, number));
    paint(colors);
    if (heading === null || !goTo(heading)) OrbePosition.place(place, isFresh);
    OrbeFind.refresh(text, maximum);
    await painted();
  }

  function clear() {
    getSelection().removeAllRanges();
    OrbeFind.clear();
    for (const block of shown.blocks) {
      for (const node of block.nodes) node.remove();
    }
    shown.blocks = [];
    OrbePosition.reset();
  }

  function color({ number, colors }) {
    if (number !== shown.number) return;
    paint(colors);
    OrbePosition.invalidate();
    OrbeFind.rebind();
  }

  // 見出しの名前（GitHub と同じ規則）。
  function slug(text) {
    return text
      .trim()
      .toLowerCase()
      .replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, "")
      .replaceAll(" ", "-");
  }

  // `#` より後ろの名前が指す要素。先に文書が書いた名前から、次に見出しの字から探す。
  function target(name) {
    for (const element of main.querySelectorAll("[data-anchor]")) {
      if (element.dataset.anchor === name) return element;
    }
    const counts = new Map();
    for (const heading of main.querySelectorAll("h1, h2, h3, h4, h5, h6")) {
      const base = slug(heading.textContent);
      const count = counts.get(base) ?? 0;
      counts.set(base, count + 1);
      if ((count === 0 ? base : `${base}-${count}`) === name.toLowerCase()) return heading;
    }
    return null;
  }

  // 見出しへ移動する。無ければ動かず false。
  function goTo(fragment) {
    let name = fragment;
    try {
      name = decodeURIComponent(fragment);
    } catch {}
    const element = target(name);
    if (!element && name !== "" && name.toLowerCase() !== "top") return false;
    OrbePosition.reveal(element);
    return true;
  }

  const link = (event) =>
    event.target instanceof Element ? event.target.closest("a[data-link]") : null;

  document.addEventListener("click", (event) => {
    const found = link(event);
    if (!found) return;
    event.preventDefault();
    if (!getSelection().isCollapsed) return;
    const destination = found.dataset.link.trim();
    if (destination.startsWith("#")) {
      goTo(destination.slice(1));
    } else {
      send("link", { destination });
    }
  });

  let isHovering = false;
  function hover(event) {
    const found = link(event);
    if (!found && !isHovering) return;
    isHovering = Boolean(found);
    send("hover", {
      destination: found ? found.dataset.link.trim() : null,
      x: event.clientX,
      y: event.clientY,
    });
  }
  // スクロールでリンクがポインタの下に来たときは、`mouseover` だけが届く。
  document.addEventListener("mouseover", hover);
  document.addEventListener("mousemove", hover);
  document.documentElement.addEventListener("mouseleave", hover);

  // 見えている字が変わった後の始末——区画を測り直し、検索の一致を探し直す。
  function textDidChange() {
    OrbePosition.invalidate();
    OrbeFind.refresh();
  }

  // 折りたたみの開閉で、見えている字が変わる。
  document.addEventListener("toggle", textDidChange, true);

  // 選択——1 行以内の字だけを知らせる。ブロックをまたぐ選択は、文字列を組み立てずに空とする。
  document.addEventListener("selectionchange", () => {
    const selection = getSelection();
    const range = selection.rangeCount > 0 ? selection.getRangeAt(0) : null;
    const container = range?.commonAncestorContainer;
    const isWide = !container || container === main || !main.contains(container);
    const text = isWide ? "" : selection.toString();
    send("selection", { text: text.includes("\n") ? "" : text });
  });

  // 読めなかった画像を、代替テキストに替える。
  document.addEventListener(
    "error",
    (event) => {
      if (event.target.localName !== "img") return;
      const image = event.target.closest("picture") ?? event.target;
      const made = OrbeRebuild.alternative(event.target.alt);
      for (const block of shown.blocks) {
        block.nodes = block.nodes.map((node) => (node === image ? made : node));
      }
      image.replaceWith(made);
      OrbePosition.invalidate();
    },
    true);

  return { main, scroller, shown, send, show, clear, color, goTo };
})();
