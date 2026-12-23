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

  // 今の本文の絵に替える。読み込み終えるまで、前の絵を残す。
  async function show({ number, version, title, lead }) {
    OrbeView.begin(number, version);
    const image = new Image();
    image.src = `orbe-rendered://rendered/picture/${number}/${version}`;
    const isShowable = await image.decode().then(
      () => image.naturalWidth > 0 && image.naturalHeight > 0,
      () => false);
    if (number !== shown.number || version !== shown.version) return;
    main.className = "picture";
    main.replaceChildren(isShowable ? image : message(title, lead));
    await OrbeView.painted();
  }

  return { show };
})();
