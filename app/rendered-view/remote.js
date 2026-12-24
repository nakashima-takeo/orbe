// 外部（`https`）の画像——取得してよい行き先の画像だけを面に置き、ほかは、押すと読み込む枠に替える。作り直し（rebuild.js）は、
// 外部の行き先を、読み込みの起きない `data-remote` に入れる。`src` と `srcset` へ移すのは、`load` だけ。
const OrbeRemote = (() => {
  "use strict";

  // 枠に替えた画像の、元の要素。
  const held = new WeakMap();

  // `root` とその中の、外部の行き先を持つ要素。
  const remotes = (root) =>
    root.nodeType === Node.ELEMENT_NODE
      ? [root, ...root.querySelectorAll("[data-remote]")].filter(({ dataset }) => dataset.remote)
      : [];

  // `root`（枠なら、元の画像）に書かれた外部の行き先。
  const destinations = (root) =>
    remotes(held.get(root) ?? root).map(({ dataset }) => dataset.remote);

  // 枠 `frame` を押すと、今の外観で要求する行き先（外部に無ければ、先頭の 1 つ）。
  function destination(frame) {
    const found = remotes(held.get(frame));
    const chosen = found.find(({ media }) => !media || matchMedia(media).matches);
    return (chosen ?? found[0]).dataset.remote;
  }

  // 画像 `image` の外部の行き先がすべて `allowed` に在れば、読み込ませて true を返す。`source` が先に並ぶので、合わない外観の
  // 画像は要求されない。
  function load(image, allowed) {
    const found = remotes(image);
    if (!found.every(({ dataset }) => allowed.has(dataset.remote))) return false;
    for (const element of found) {
      element[element.localName === "source" ? "srcset" : "src"] = element.dataset.remote;
      delete element.dataset.remote;
    }
    return true;
  }

  // 画像 `image` の代わりに置く枠。`action` の `%@` はサーバーの名前。文言は CSS で出し、検索とコピーに入れない。
  function frame(image, action) {
    const { alt, dataset } = image.localName === "img" ? image : image.querySelector("img");
    const hosts = new Set(destinations(image).map((url) => new URL(url).host));
    const made = OrbeRebuild.alternative(alt, dataset.label);
    made.classList.add("held");
    made.dataset.action = action.replace("%@", () => [...hosts].join(", "));
    made.setAttribute("role", "button");
    made.setAttribute("aria-label", `${made.textContent} ${made.dataset.action}`);
    held.set(made, image);
    return made;
  }

  // 画像か枠 `element` を、取得してよい行き先 `allowed` に合わせて替えたもの（替えなければ同じもの）。
  function settled(element, allowed, action) {
    const image = held.get(element) ?? element;
    if (!load(image, allowed)) return image === element ? frame(image, action) : element;
    if (image !== element) OrbeView.renew(image);
    return image;
  }

  // ブロックの列 `blocks` の画像と枠を、取得してよい行き先 `allowed` に合わせる。`picture` の中の画像は、`picture` ごと 1 枚と
  // 数える。
  function apply(blocks, allowed, action) {
    const settle = (node) => {
      if (node.nodeType !== Node.ELEMENT_NODE) return node;
      const found = [node, ...node.querySelectorAll("img, .held")]
        .filter((element) => element.matches("img, .held"))
        .map((element) => element.closest("picture") ?? element);
      let root = node;
      for (const element of new Set(found)) {
        const next = settled(element, allowed, action);
        if (next === element) continue;
        element.replaceWith(next);
        if (element === node) root = next;
      }
      return root;
    };
    for (const block of blocks) block.nodes = block.nodes.map(settle);
  }

  return { destinations, destination, apply };
})();
