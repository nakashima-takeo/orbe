// 文書から作った HTML を、許した要素と属性だけで作り直す。許可リストに無いものは、何であっても面に出ない。
const OrbeRebuild = (() => {
  "use strict";

  // 残す要素。ここに無い要素は外側だけを外し、子を同じ規則で作り直す。
  const ALLOWED = new Set(
    (
      "a abbr address article aside b bdi bdo blockquote br caption center cite code col colgroup " +
      "dd del details dfn div dl dt em figcaption figure footer h1 h2 h3 h4 h5 h6 header hr i img " +
      "ins kbd li mark nav ol p picture pre q rt ruby s samp section small source span strike " +
      "strong sub summary sup table tbody td tfoot th thead time tr tt u ul var wbr"
    ).split(" "));

  // 子ごと捨てる要素——中身が、読ませるための字ではない。
  const DROPPED = new Set(
    (
      "datalist iframe math noembed noframes rp script select style svg template textarea title"
    ).split(" "));

  // 検索が、前後の字と続けて読む要素。これに無い要素と並ぶ字は、強調が付くように包む（→ `wrapTexts`）。字を区切る `br` は
  // 含めない。
  const INLINE = new Set(
    (
      "a abbr b bdi bdo cite code del dfn em i ins kbd mark picture q rt ruby s samp small span " +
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

  // 書かれた HTML を読むときに置く印の名前。文書が同じ名前を書けないよう、毎回変える。
  const MARK = `orbe-${Math.random().toString(36).slice(2)}`;

  // HTML を本文の中身として読む所。範囲は、生きている数だけ文書の変更を遅くするので、1 つを使い回す。
  const reader = workshop.createRange();
  reader.selectNodeContents(workshop.body);

  const escape = (text) => text.replaceAll("&", "&amp;").replaceAll("<", "&lt;");

  // HTML `source` を読む。`end` は、後ろに続く中身が入る所の印。`source` が後ろを飲み込むなら null。
  function read(source) {
    const content = reader.createContextualFragment(`${source}<${MARK}></${MARK}>`);
    return { content, end: content.querySelector(MARK) };
  }

  // 書かれた HTML の列 `sources` のうち、対の無いタグを持つものの番号。
  function unpaired(sources) {
    const found = new Set();
    const starts = new Map();
    sources.forEach((source, index) => {
      for (const [, slash, written] of source.matchAll(/<(\/?)([a-z][^\s/>]*)/gi)) {
        const name = written.toLowerCase();
        if (!starts.has(name)) starts.set(name, []);
        const start = slash ? starts.get(name).pop() : undefined;
        if (start !== undefined) {
          found.delete(start);
          continue;
        }
        found.add(index);
        if (!slash) starts.get(name).push(index);
      }
    });
    return found;
  }

  // チェックリストの箱か。
  const isCheckbox = (element) =>
    element?.localName === "input" && element.getAttribute("type") === "checkbox";

  // `parent` の直下に書かれた HTML を要素に替える。Markdown から作った要素は印に替えて一緒に読むので、書かれた HTML に
  // 飲み込まれない。後ろを飲み込む HTML と、残さない要素の対の無いタグは、書かれた字のまま出す。
  function expand(parent) {
    const nodes = [...parent.childNodes];
    const sources = nodes.map((node) => (node.localName === "orbe-html" ? node.textContent : ""));
    const alone = unpaired(sources);
    const isText = (source, index) => {
      // 先読みが無いと、閉じない長い名前を 1 字ずつ短く区切って読み直し、長さの 2 乗の時間がかかる。
      const name = /^\s*<\/?([a-z][^\s/>]*)(?=[\s/>])[^<]*>\s*$/i.exec(source)?.[1].toLowerCase();
      const isPaired = name && !alone.has(index);
      const { end } = read(isPaired ? `${source}</${name}>` : source);
      const made = end?.previousElementSibling;
      const isRemoved = name && !ALLOWED.has(made?.localName ?? name) && !isCheckbox(made);
      return !end || (isRemoved && !isPaired);
    };
    const { content, end } = read(
      nodes
        .map((node, index) => {
          const source = sources[index];
          if (source) return isText(source, index) ? escape(source) : source;
          if (node.nodeType === Node.TEXT_NODE) return escape(node.data);
          const mark = node.cloneNode(false);
          mark.setAttribute(MARK, index);
          return mark.outerHTML;
        })
        .join(""));
    // 閉じていない要素に、後ろの本文を隠させない。
    for (let open = end?.parentElement, outer; open; open = outer) {
      outer = open.parentElement;
      if (open.localName === "details") open.setAttribute("open", "");
      if (DROPPED.has(open.localName)) open.replaceWith(...open.childNodes);
    }
    end?.remove();
    // `picture` は、画像を出さないとき、中身ごと枠に替わる。中には画像 1 枚——最初の `img` と、その前の `source`——だけを残し、
    // ほかは書かれた順のまま前後へ出す。
    for (const picture of content.querySelectorAll("picture")) {
      const children = [...picture.childNodes];
      const image = children.findIndex(({ localName }) => localName === "img");
      const isPart = ({ localName }) => localName === "source" || localName === "img";
      picture.before(...children.slice(0, image + 1).filter((child) => !isPart(child)));
      picture.after(...children.slice(image + 1));
    }
    // `data-sourcepos` は cmark の付ける範囲の印なので、文書が書いたものは外す。
    for (const written of content.querySelectorAll("[data-sourcepos]")) {
      written.removeAttribute("data-sourcepos");
    }
    for (const mark of content.querySelectorAll(`[${MARK}]`)) {
      mark.replaceWith(nodes[mark.getAttribute(MARK)]);
    }
    parent.replaceChildren(content);
  }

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

  // 候補のうち、出せる最初の 1 つの、書かれた行き先と URL。候補を並べて残すと、窓の幅や画素の密度で要求が変わり、その違いが外へ伝わる。
  function firstCandidate(srcset, number) {
    for (const [candidate] of srcset.matchAll(/[^\s,]\S*(?:\s+[^,]*)?/g)) {
      // 後読みが無いと、末尾でないコンマの列を途中からも読み直し、長さの 2 乗の時間がかかる。
      const source = candidate.split(/\s/)[0].replace(/(?<!,),+$/, "");
      const url = imageURL(source, number);
      if (url) return { source, url };
    }
    return null;
  }

  // 画像の行き先 `url` を、要素 `element` の属性 `name` に入れる。`https` は、読み込みの起きない属性に入れる（→ remote.js）。
  function assign(element, name, url) {
    if (url.startsWith("https:")) element.dataset.remote = url;
    else element.setAttribute(name, url);
  }

  // 書かれた行き先を示す字——ファイル名、無ければ行き先そのもの。`data:` は、中身を出さず種類まで。
  function label(source) {
    const destination = source.trim();
    const [data] = /^data:[^;,]*/i.exec(destination) ?? [];
    if (data) return data;
    const name = destination.split(/[?#]/)[0].split(/[\\/]/).pop() || destination;
    try {
      return decodeURIComponent(name);
    } catch {
      return name;
    }
  }

  // 出せない画像の代わりに置く、代替テキスト（空なら、行き先を示す字 `label`）。
  function alternative(text, label) {
    const span = workshop.createElement("span");
    span.className = "alternative";
    span.textContent = text.trim() === "" ? label : text;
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

  // `picture` の `source` を、`img` と同じ側（外部か手元）のものだけにする。両方を残すと、手元の画像を読み直すだけで、外部の画像の
  // 要求が出ることがある。
  function removeMixedSources(picture) {
    const isRemote = ({ dataset }) => Boolean(dataset.remote);
    for (const part of [...picture.children]) {
      if (isRemote(part) !== isRemote(picture.lastElementChild)) part.remove();
    }
  }

  class Builder {
    constructor(number) {
      this.number = number;
      // 要素と、元の本文での範囲 [行, 桁, 行, 桁]。
      this.ranges = [];
      // Markdown のコードブロックの中身と、始まりの行と、言語。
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
      if (isCheckbox(node)) {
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
      if (name === "picture") removeMixedSources(made);
      if ([...made.children].some((child) => !INLINE.has(child.localName))) wrapTexts(made);
      if (name === "pre" && range && made.firstChild?.localName === "code") {
        const language = node.querySelector("code").getAttribute("class");
        this.codes.push({ element: made.firstChild, line: Number(range[1]), language });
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
      const source = node.getAttribute("src") ?? "";
      const direct = imageURL(source, this.number);
      const candidate =
        direct ? null : firstCandidate(node.getAttribute("srcset") ?? "", this.number);
      const url = direct ?? candidate?.url;
      if (!url) return alternative(text, label(source));
      const made = workshop.createElement("img");
      this.attributes("img", node, made);
      made.alt = text;
      made.dataset.label = label(source) || label(candidate.source);
      assign(made, "src", url);
      return made;
    }

    // 明暗で画像を替えるものだけを残す。ほかの条件を残すと、窓の大きさなどが外へ伝わる。
    source(node, into) {
      const media = /^\(\s*prefers-color-scheme\s*:\s*(dark|light)\s*\)$/i.exec(
        (node.getAttribute("media") ?? "").trim());
      const candidate = firstCandidate(node.getAttribute("srcset") ?? "", this.number);
      if (into.localName !== "picture" || !media || !candidate) return;
      const made = workshop.createElement("source");
      made.media = `(prefers-color-scheme: ${media[1].toLowerCase()})`;
      assign(made, "srcset", candidate.url);
      into.append(made);
    }
  }

  // 最上位のブロックの列に作り直す。`key` は、元の本文での位置に依らない中身——HTML と、範囲を持つ要素の並びと、コードの言語。
  function blocks(html, number) {
    const body = new DOMParser().parseFromString(html, "text/html").body;
    const written = [...body.querySelectorAll("orbe-html")];
    new Set(written.map((node) => node.parentNode)).forEach(expand);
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
        key: JSON.stringify([
          holder.innerHTML,
          builder.ranges.map(({ element }) => element.localName),
          builder.codes.map(({ language }) => language),
        ]),
        ranges: builder.ranges,
        codes: builder.codes,
      });
    }
    return result;
  }

  return { INLINE, workshop, blocks, alternative };
})();
