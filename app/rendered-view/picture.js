// SVG の絵を描く側。文書を画像として読み込むので、WebKit は中のスクリプトを動かさず、外部の参照も読み込まない。
const OrbePicture = (() => {
  "use strict";

  const { main, shown } = OrbeView;

  // 絵を出せないときの、見出しと案内。
  function message(title, lead) {
    const element = document.createElement("div");
    element.className = "message";
    for (const text of [title, lead]) {
      const line = document.createElement("p");
      line.textContent = text;
      element.append(line);
    }
    return element;
  }

  // 置いた絵 `image` の、元の幅か高さが 0 か。`naturalWidth` と `naturalHeight` は整数に丸まるので、0 の辺は、丸めない元の
  // 大きさ（`max-content`）を見る。こちらは、片方の辺だけの指定ではもう片方が 0 になるので、単独では使えない。
  function isEmpty(image) {
    image.style.width = image.style.height = "max-content";
    const { width, height } = image.getBoundingClientRect();
    image.removeAttribute("style");
    return (image.naturalWidth || width) === 0 || (image.naturalHeight || height) === 0;
  }

  // 今の本文の絵に替える。読み込み終えるまで、前の絵を残す。
  async function show({ number, version, title, lead }) {
    OrbeView.begin(number, version);
    const image = new Image();
    image.src = `orbe-rendered://rendered/picture/${number}/${version}`;
    const isReadable = await image.decode().then(() => true, () => false);
    if (number !== shown.number || version !== shown.version) return;
    main.className = "picture";
    main.replaceChildren(image);
    if (!isReadable || isEmpty(image)) main.replaceChildren(message(title, lead));
    await OrbeView.painted();
  }

  return { show };
})();
