// 文書から作った HTML を、許した要素と属性だけで作り直す。許可リストに無いものは、何であっても面に出ない。
const OrbeRebuild = (() => {
  "use strict";

  // 残す要素。ここに無い要素は外側だけを外し、子を同じ規則で作り直す。
  const ALLOWED = new Set(
    (
      "a abbr address article aside b bdi bdo blockquote br caption center cite code col colgroup " +
      "dd del details dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hr i img " +
      "ins kbd li mark nav ol p picture pre q rp rt ruby s samp section small source span strike " +
      "strong sub summary sup table tbody td tfoot th thead time tr tt u ul var wbr"
    ).split(" "));

  // 子ごと捨てる要素。
  const DROPPED = new Set(
    (
      "applet area audio base button canvas datalist embed fieldset frame frameset head iframe input " +
      "keygen link map math meta meter noembed noframes noscript object optgroup option output " +
      "param progress script select slot style svg template textarea title track video"
    ).split(" "));

  // 行の中に並ぶ要素。
  const INLINE = new Set(
    (
      "a abbr b bdi bdo cite code del dfn em i ins kbd mark picture q rp rt ruby s samp small span " +
      "strike strong sub sup time tt u var wbr"
    ).split(" "));

  const COMMON = ["align", "title", "dir", "lang"];
  const ATTRIBUTES = {
    col: ["valign", "width"],
    colgroup: ["valign", "width"],
    details: ["open"],
    hr: ["width"],
    img: ["width", "height"],
    li: ["value"],
    ol: ["start", "type"],
    table: ["width"],
    td: ["valign", "width", "height", "colspan", "rowspan"],
    th: ["valign", "width", "height", "colspan", "rowspan"],
    tr: ["valign"],
  };

  // 組み立てる間の置き場。表示中の文書で組むと、画像の要求が途中の値で出る。
  const workshop = document.implementation.createHTMLDocument("");

  const SOURCE_RANGE = /^(\d+):(\d+)-(\d+):(\d+)$/;

  // 画像の行き先。`https` はそのまま、相対は Orbe が画像を渡すスキームへ。ほかは出さない（null）。
  function imageURL(raw, number) {
    const reference = raw.replace(/[\t\n\r]/g, "").trim();
    if (reference === "" || /^[\\/]{2}/.test(reference)) return null;
    let absolute = null;
    try {
      absolute = new URL(reference);
    } catch {}
    if (absolute) return absolute.protocol === "https:" ? absolute.href : null;
    return `orbe-rendered://rendered/image/${number}?${encodeURIComponent(reference)}`;
  }

  // 候補のうち、出せる最初の 1 つ。候補を並べて残すと、窓の幅や画素の密度で要求が変わり、外へ伝わる。
  function firstCandidate(srcset, number) {
    for (const [candidate] of srcset.matchAll(/[^\s,]\S*(?:\s+[^,]*)?/g)) {
      const url = imageURL(candidate.split(/\s/)[0].replace(/,+$/, ""), number);
      if (url) return url;
    }
    return null;
  }

  // 出せない画像の代わりに置く、代替テキスト。
  function alternative(text) {
    const span = workshop.createElement("span");
    span.className = "alternative";
    span.textContent = text;
    return span;
  }

  // `parent` の直下の字を要素で包む。ブロックと並ぶ字は要素の無い箱に入り、WebKit はそこに `::highlight` を当てない。
  function wrapTexts(parent) {
    for (const node of [...parent.childNodes]) {
      if (node.nodeType !== Node.TEXT_NODE || node.data.trim() === "") continue;
      const span = workshop.createElement("span");
      node.replaceWith(span);
      span.append(node);
    }
  }

  class Builder {
    constructor(number) {
      this.number = number;
      // 要素と、元の本文での範囲 [行, 桁, 行, 桁]。
      this.ranges = [];
      // Markdown のコードブロックの中身と、始まりの行。
      this.codes = [];
    }

    children(from, into) {
      for (const node of from.childNodes) this.append(node, into);
    }

    append(node, into) {
      if (node.nodeType === Node.TEXT_NODE) {
        into.append(node.data);
        return;
      }
      if (node.nodeType !== Node.ELEMENT_NODE) return;
      const name = node.localName;
      if (name === "input" && node.getAttribute("type") === "checkbox") {
        into.append(this.checkbox(node));
      } else if (name === "img") {
        into.append(this.image(node));
      } else if (name === "source") {
        this.source(node, into);
      } else if (DROPPED.has(name)) {
        return;
      } else if (ALLOWED.has(name) && node.namespaceURI === "http://www.w3.org/1999/xhtml") {
        into.append(this.element(name, node));
      } else {
        this.children(node, into);
      }
    }

    element(name, node) {
      const made = workshop.createElement(name);
      this.attributes(name, node, made);
      const range = SOURCE_RANGE.exec(node.getAttribute("data-sourcepos") ?? "");
      if (range) this.ranges.push({ element: made, range: range.slice(1).map(Number) });
      if (name === "a" && node.hasAttribute("href")) {
        made.setAttribute("data-link", node.getAttribute("href"));
        made.setAttribute("role", "link");
      }
      const anchor = node.getAttribute("id") ?? node.getAttribute("name");
      if (anchor) made.setAttribute("data-anchor", anchor);
      this.children(node, made);
      if ([...made.children].some((child) => !INLINE.has(child.localName))) wrapTexts(made);
      if (name === "pre" && range && made.firstChild?.localName === "code") {
        this.codes.push({ element: made.firstChild, line: Number(range[1]) });
      }
      return made;
    }

    attributes(name, node, made) {
      for (const attribute of COMMON.concat(ATTRIBUTES[name] ?? [])) {
        if (node.hasAttribute(attribute)) {
          made.setAttribute(attribute, node.getAttribute(attribute));
        }
      }
    }

    checkbox(node) {
      const made = workshop.createElement("input");
      made.type = "checkbox";
      made.disabled = true;
      if (node.hasAttribute("checked")) made.setAttribute("checked", "");
      return made;
    }

    image(node) {
      const text = node.getAttribute("alt") ?? "";
      const url =
        imageURL(node.getAttribute("src") ?? "", this.number) ??
        firstCandidate(node.getAttribute("srcset") ?? "", this.number);
      if (!url) return alternative(text);
      const made = workshop.createElement("img");
      this.attributes("img", node, made);
      made.alt = text;
      made.src = url;
      return made;
    }

    // 明暗で画像を替えるものだけを残す。ほかの条件は、窓の大きさなどが外へ伝わる。
    source(node, into) {
      const media = /^\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)$/i.exec(
        (node.getAttribute("media") ?? "").trim());
      const url = firstCandidate(node.getAttribute("srcset") ?? "", this.number);
      if (into.localName !== "picture" || !media || !url) return;
      const made = workshop.createElement("source");
      made.media = `(prefers-color-scheme: ${media[1].toLowerCase()})`;
      made.srcset = url;
      into.append(made);
    }
  }

  // 最上位のブロックの列に作り直す。`key` は、元の本文での位置に依らない中身。
  function blocks(html, number) {
    const body = new DOMParser().parseFromString(html, "text/html").body;
    const result = [];
    for (const node of body.childNodes) {
      if (node.nodeType === Node.TEXT_NODE && node.data.trim() === "") continue;
      const builder = new Builder(number);
      const holder = workshop.createElement("div");
      builder.append(node, holder);
      wrapTexts(holder);
      if (!holder.hasChildNodes()) continue;
      result.push({
        nodes: [...holder.childNodes],
        key: holder.innerHTML,
        ranges: builder.ranges,
        codes: builder.codes,
      });
    }
    return result;
  }

  return { INLINE, blocks, alternative };
})();
