// 外部（`https`）の画像——取得してよい画像だけを要求して本文に置き、ほかは、押すと読み込む枠にする。作り直し（rebuild.js）は、
// 外部の行き先を、読み込みの起きない `data-remote` に入れる。
//
// どの画像を何枚要求するかは、取得してよい画像の組と枚数だけで決める（`request`）。本文には、要求した画像の要素を置くだけで、
// 足りなければ枠のままにする（`fill`）。今の本文を見て要求すると、本文を書き換えるだけで、内容を要求の有無に載せて外へ送れる。
const OrbeRemote = (() => {
  "use strict";

  // 要求した画像の要素の列。鍵は行き先の組（`signature`）。本文から外れた画像も、面を空にするまで持つ。
  const requested = new Map();
  // 枠に替えた、書かれた画像。
  const held = new WeakMap();

  // 画像 `image`（`img` か、それを含む `picture`）の、行き先を持つ要素。`img` が最後に並ぶ。
  const parts = (image) => (image.localName === "img" ? [image] : [...image.children]);

  // 画像 `image` の、外部の行き先を持つ要素。
  const remotes = (image) => parts(image).filter(({ dataset }) => dataset.remote);

  // ブロック `block` に書かれた外部の画像。`picture` の中の画像は、`picture` ごと 1 枚と数える。
  function images(block) {
    const found = block.nodes
      .filter(({ nodeType }) => nodeType === Node.ELEMENT_NODE)
      .flatMap((node) => [node, ...node.querySelectorAll("[data-remote]")])
      .filter(({ dataset }) => dataset.remote)
      .map((part) => part.closest("picture") ?? part);
    return [...new Set(found)].filter((image) => parts(image).at(-1).localName === "img");
  }

  // 書かれた画像 `image` の行き先の組。外部のどれを要求するかは、手元の画像の行き先も含めた並びで決まるので、すべて含める。
  function signature(image) {
    const destination = ({ dataset, src, srcset }) =>
      dataset.remote ?? decodeURIComponent((src || srcset).split("?")[1]);
    return JSON.stringify([
      image.localName, ...parts(image).map((part) => [part.media ?? "", destination(part)]),
    ]);
  }

  // ブロックの列 `blocks` に書かれた外部の画像の、組ごとの枚数。
  function count(blocks) {
    const counts = {};
    for (const name of blocks.flatMap(images).map(signature)) {
      counts[name] = (counts[name] ?? 0) + 1;
    }
    return counts;
  }

  // 組 `name` の画像を作り、要求する。外部の行き先を `src` と `srcset` に入れるのは、ここだけ。別の文書で組み立ててから移すと、
  // 今の外観に合う行き先だけが要求される。
  function make(name) {
    const { workshop, imageURL } = OrbeRebuild;
    const [kind, ...destinations] = JSON.parse(name);
    const made = destinations.map(([media, destination]) => {
      const part = workshop.createElement(media ? "source" : "img");
      if (media) part.media = media;
      part[media ? "srcset" : "src"] = imageURL(destination, OrbeView.shown.number);
      return part;
    });
    if (kind === "img") return document.adoptNode(made[0]);
    const picture = workshop.createElement("picture");
    picture.append(...made);
    return document.adoptNode(picture);
  }

  // 取得してよい画像 `permitted`（組ごとの枚数）のうち、まだ要求していない分を要求する。
  function request(permitted) {
    for (const [name, count] of Object.entries(permitted)) {
      const made = requested.get(name) ?? [];
      while (made.length < count) made.push(make(name));
      requested.set(name, made);
    }
  }

  // 書かれた画像 `image` の代わりに置く枠。`action` の `%@` はサーバーの名前。文言は CSS で出し、検索とコピーに入れない。
  function frame(image, action) {
    const { alt, dataset } = parts(image).at(-1);
    const hosts = new Set(remotes(image).map(({ dataset }) => new URL(dataset.remote).host));
    const made = OrbeRebuild.alternative(alt, dataset.label);
    made.classList.add("held");
    made.dataset.action = action.replace("%@", () => [...hosts].join(", "));
    made.setAttribute("role", "button");
    made.setAttribute("aria-label", `${made.textContent} ${made.dataset.action}`);
    held.set(made, image);
    return made;
  }

  // 面に置く前のブロックの列 `blocks` の、外部の画像をすべて枠に替える。
  function hold(blocks, action) {
    for (const block of blocks) {
      for (const image of images(block)) {
        const made = frame(image, action);
        block.nodes = block.nodes.map((node) => (node === image ? made : node));
        image.replaceWith(made);
      }
    }
  }

  // 要求した画像 `image` に、書かれた画像 `written` の、行き先以外の属性をコピーする。
  function rewrite(image, written) {
    const pairs = [[image, written], [parts(image).at(-1), parts(written).at(-1)]];
    for (const [element, source] of pairs) {
      const names = new Set([...element.getAttributeNames(), ...source.getAttributeNames()]);
      for (const name of names) {
        if (name === "src" || name === "data-remote") continue;
        if (source.hasAttribute(name)) element.setAttribute(name, source.getAttribute(name));
        else element.removeAttribute(name);
      }
    }
  }

  // 本文の枠を、要求した画像のうち、本文に置いていないものに替える。読めなかった画像は、代替テキストにする。
  function fill() {
    const { main, failed } = OrbeView;
    const placed = new Set(
      [...main.querySelectorAll(".alternative")].map((element) => failed.get(element)));
    const spares = new Map();
    for (const [name, made] of requested) {
      spares.set(name, made.filter((image) => !main.contains(image) && !placed.has(image)));
    }
    for (const frame of main.querySelectorAll(".held")) {
      const written = held.get(frame);
      const image = spares.get(signature(written))?.pop();
      if (!image) continue;
      rewrite(image, written);
      OrbeView.renew(image);
      const { complete, naturalWidth } = parts(image).at(-1);
      const isBroken = complete && naturalWidth === 0;
      OrbeView.exchange(frame, isBroken ? OrbeView.alternative(image) : image);
    }
  }

  // 枠 `frame` を押すと、今の外観で要求する行き先（今の外観に合うものが外部の行き先に無ければ、その先頭の 1 つ）。
  function destination(frame) {
    const found = remotes(held.get(frame));
    const chosen = found.find(({ media }) => !media || matchMedia(media).matches);
    return (chosen ?? found[0]).dataset.remote;
  }

  // 枠 `frame` を押したときに許す、組ごとの枚数——本文に在る同じ組の枠を、すべて画像に替えられるだけの数。
  function pressed(frame) {
    const name = signature(held.get(frame));
    const frames = [...OrbeView.main.querySelectorAll(".held")];
    const same = frames.filter((other) => signature(held.get(other)) === name);
    return { [name]: (requested.get(name)?.length ?? 0) + same.length };
  }

  return { count, request, hold, fill, destination, pressed, clear: () => requested.clear() };
})();
