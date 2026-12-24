// 整形した文書を描く側。中身の差し替え・コードの色・見出しへの移動・リンクと枠のクリックとホバー・選択の知らせ・読めない画像の
// 代替・変わった画像の読み直しを行う（外部の画像は remote.js、位置は position.js、検索は find.js）。リンクを開くか、外部の画像を
// 取得してよいかなどの判断は、Swift 側に置く。
const OrbeView = (() => {
  "use strict";

  const main = document.querySelector("main");
  const scroller = document.scrollingElement;
  const send = (kind, body) =>
    window.webkit.messageHandlers.orbe.postMessage({ kind, number: shown.number, ...body });

  // 見せている中身。
  const shown = { number: 0, version: 0, blocks: [], lines: [0] };

  // 代替テキストに替えた画像の、元の要素。
  const failed = new WeakMap();
  // 手元の画像を読み直した回数。鍵は、URL の `?` より後ろ（書かれた行き先）。
  const revisions = new Map();
  const LOCAL_IMAGE = /^(orbe-rendered:\/\/rendered\/image\/\d+)(?:\/\d+)?\?(.*)$/;

  // `root` の中の手元の画像の URL に、読み直した回数を入れる（同じ URL のままだと、WebKit は前の画像を使う）。替えたものがあれば true。
  // 明暗の一方が外部の画像で、今そちらを出しているものは替えない——替えると、WebKit が外部の画像を要求し直すことがある。
  function renew(root) {
    if (root.nodeType !== Node.ELEMENT_NODE) return false;
    let isRenewed = false;
    for (const element of [root, ...root.querySelectorAll("img, source")]) {
      const image = element.closest("picture")?.querySelector("img") ?? element;
      if (image.currentSrc?.startsWith("https:")) continue;
      const name = element.localName === "source" ? "srcset" : "src";
      const old = element.getAttribute(name) ?? "";
      const [, base, reference] = LOCAL_IMAGE.exec(old) ?? [];
      if (!revisions.has(reference)) continue;
      const url = `${base}/${revisions.get(reference)}?${reference}`;
      if (url === old) continue;
      element.setAttribute(name, url);
      isRenewed = true;
    }
    return isRenewed;
  }

  // 見えている要素 `old` を `next` に替える。
  function exchange(old, next) {
    if (old.parentNode === main) {
      for (const block of shown.blocks) {
        block.nodes = block.nodes.map((node) => (node === old ? next : node));
      }
    }
    old.replaceWith(next);
  }

  // 読めなかった画像 `image` の代わりに置く、代替テキスト。
  function alternative(image) {
    const { alt, dataset } = image.localName === "img" ? image : image.querySelector("img");
    const made = OrbeRebuild.alternative(alt, dataset.label);
    failed.set(made, image);
    return made;
  }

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
      for (const node of block.nodes) {
        renew(node);
        main.insertBefore(node, following);
      }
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

  // `watch` に渡した関数が呼ばれるか、見えているかが変わるまで待つ。
  const untilVisibilityChangesOr = (watch) =>
    new Promise((resolve) => {
      const finish = () => {
        document.removeEventListener("visibilitychange", finish);
        resolve();
      };
      document.addEventListener("visibilitychange", finish);
      watch(finish);
    });

  // 描いた内容が画面に載るまで待つ。見えていない面にはフレームが来ないので、待たない。
  async function painted() {
    if (document.hidden) return;
    await untilVisibilityChangesOr((finish) =>
      requestAnimationFrame(() => requestAnimationFrame(finish)));
  }

  // 見せる文書の番号と、本文の版を替える。番号が替われば、前の中身を残さず、true を返す。
  function begin(number, version) {
    const isFresh = number !== shown.number;
    if (isFresh) clear();
    shown.number = number;
    shown.version = version;
    return isFresh;
  }

  // Swift が呼ぶ口。番号が今と違う呼び出しは、前に見せた文書へのものなので捨てる。

  // 空の状態が画面に載るまで待つ。面が本体に載った直後は、見えたことがまだ伝わっていないことがあるので、少し待つ。
  async function prepare() {
    if (document.hidden) await untilVisibilityChangesOr((finish) => setTimeout(finish, 100));
    await painted();
  }

  // 中身を入れ、位置と検索の強調を合わせる。`allowed` は、取得してよい外部の画像（→ remote.js）。`opened` は、文書を開いたときの
  // 本文の HTML（今の本文と同じなら true、開いたものとして数える前と、画像を読み取った後は null）。その本文に書かれた外部の画像も
  // 取得してよいものとし、Swift に知らせる。
  async function show({
    number, version, html, opened, allowed, action, lines, colors, place, heading, text, maximum,
  }) {
    const isFresh = begin(number, version);
    shown.lines = lines;
    const next = OrbeRebuild.blocks(html, number);
    OrbeRemote.request(allowed);
    if (opened !== null) {
      const images = OrbeRemote.count(opened === true ? next : OrbeRebuild.blocks(opened, number));
      OrbeRemote.request(images);
      send("opened", { images });
    }
    OrbeRemote.hold(next, action);
    replace(next);
    OrbeRemote.fill();
    paint(colors);
    if (heading === null || !goTo(heading)) OrbePosition.place(place, isFresh);
    OrbeFind.refresh(text, maximum);
    await painted();
  }

  function clear() {
    // 要素を外しても画像の読み込みは続き、後から届いた SVG は、見せていなくても解析とレイアウトが走る。
    window.stop();
    getSelection().removeAllRanges();
    OrbeFind.clear();
    OrbeRemote.clear();
    main.replaceChildren();
    main.className = "";
    shown.number = 0;
    shown.blocks = [];
    revisions.clear();
    OrbePosition.reset();
  }

  // ファイルの変わった手元の画像 `references` だけを読み直す。代替テキストに替えていた画像は、元に戻して読む。
  function reload({ number, references }) {
    if (number !== shown.number) return;
    for (const reference of references) {
      revisions.set(reference, (revisions.get(reference) ?? 0) + 1);
    }
    for (const alternative of main.querySelectorAll(".alternative")) {
      const image = failed.get(alternative);
      if (!image || !renew(image)) continue;
      exchange(alternative, image);
      textDidChange();
    }
    renew(main);
  }

  // 取得してよい外部の画像が増えた。枠を画像に替え、枠の行き先のプレビューを消す。
  function allow({ number, allowed }) {
    if (number !== shown.number) return;
    OrbeRemote.request(allowed);
    OrbeRemote.fill();
    textDidChange();
    isHovering = false;
    send("hover", { destination: null });
  }

  function color({ number, colors }) {
    if (number !== shown.number) return;
    paint(colors);
    OrbePosition.invalidate();
    OrbeFind.rebind();
  }

  // 見出しの字。画像の代わりに出した字は、GitHub の名前に入らない。
  function headingText(heading) {
    const walker = document.createTreeWalker(heading, NodeFilter.SHOW_TEXT);
    let text = "";
    while (walker.nextNode()) {
      const { data, parentElement } = walker.currentNode;
      if (!parentElement.closest(".alternative")) text += data;
    }
    return text;
  }

  // 見出しの名前（GitHub と同じ規則）。
  function slug(text) {
    return text
      .toLowerCase()
      .replace(/[^\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\p{Join_Control}\- ]/gu, "")
      .replaceAll(" ", "-");
  }

  // `#` より後ろの名前が指す要素。先に文書が書いた名前から、次に見出しの字から探す。
  function target(name) {
    for (const element of main.querySelectorAll("[data-anchor]")) {
      if (element.dataset.anchor === name) return element;
    }
    const counts = new Map();
    for (const heading of main.querySelectorAll("h1, h2, h3, h4, h5, h6")) {
      const base = slug(headingText(heading));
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
    const element = name === "" ? null : target(name);
    if (!element && name !== "" && name.toLowerCase() !== "top") return false;
    OrbePosition.reveal(element);
    return true;
  }

  // 押せる所——リンクか、読み込んでいない外部の画像の枠。
  const pressable = (event) =>
    event.target instanceof Element ? event.target.closest("a[data-link], .held") : null;

  document.addEventListener("click", (event) => {
    const found = pressable(event);
    if (!found) return;
    event.preventDefault();
    if (!getSelection().isCollapsed) return;
    if (found.matches(".held")) {
      send("image", { images: OrbeRemote.pressed(found) });
      return;
    }
    const destination = found.dataset.link.trim();
    if (destination.startsWith("#")) {
      goTo(destination.slice(1));
    } else {
      send("link", { destination });
    }
  });

  let isHovering = false;
  function hover(event) {
    const found = pressable(event);
    if (!found && !isHovering) return;
    isHovering = Boolean(found);
    send("hover", {
      destination: found && (found.dataset.link?.trim() ?? OrbeRemote.destination(found)),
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
    ({ target }) => {
      if (target.localName !== "img") return;
      const image = target.closest("picture") ?? target;
      exchange(image, alternative(image));
      textDidChange();
    },
    true);

  return {
    main, scroller, shown, failed, send, begin, painted, prepare, show, clear, allow, color, reload,
    renew, exchange, alternative, goTo,
  };
})();
