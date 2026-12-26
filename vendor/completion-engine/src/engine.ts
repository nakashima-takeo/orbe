// Orbe 補完エンジンの入口。esbuild が IIFE バンドルし JSC が evaluateScript で読む。
// host（Swift）は __orbe_buffer / __orbe_cwd を JS グローバルへ置いてから __orbe_run() を
// evaluateScript で呼ぶ。complete() は全 await が同期 native（__orbe_exec）に解決するため、
// evaluateScript 後の microtask drain で __orbe_result（JSON 文字列）が確定する。
import { Suggestion } from "./runtime/model.js";
import { CommandToken } from "./runtime/parser.js";
import { getSuggestions } from "./runtime/runtime.js";
import { formatShellText } from "./runtime/utils.js";
import { Shell } from "./utils/shell.js";

type Choice = {
  name: string;
  description: string;
  insertValue?: string;
  commitValue?: string;
  appendSpace?: boolean;
  type?: string;
};
// replaceLength: 現在トークン（activeToken）のバッファ上の原文 Unicode コードポイント数。
//   host は accept 時 cursor-replaceLength..cursor を Tab 用挿入値（insertValue ?? name）または
//   Enter 用確定値（commitValue ?? insertValue ?? name）で置換する。
// query: engine が候補の絞り込みと並べ替えに実際に使った現在トークン。候補名と直接比較できる形で、
//   常に「そのトークンの末尾部分」という不変条件が成り立つ（パスなら basename・isPathComplete なら ""）。
//   replaceLength が置換の座標であるのに対し query は照合の入力で、basename 化は不可逆ゆえ互いに導出できない。
// commandPath: 確定したコマンド列（root ＋ 走査で確定したサブコマンド）。同一 spec ノードで一意に定まる
//   名前（宣言配列の先頭）で持つので、打鍵の綴りが違っても（`npm i` / `npm install`）同じ列になる。
//   コマンド名自体の補完では空。
type EngineResult = { suggestions: Choice[]; replaceLength: number; query: string; commandPath: string[] };

const empty: EngineResult = { suggestions: [], replaceLength: 0, query: "", commandPath: [] };

const toChoice = (s: Suggestion, activeToken: CommandToken | undefined): Choice => {
  if (!s.pathy && !s.fromExec && s.insertValue != null) {
    return {
      name: s.name,
      description: s.description ?? "",
      insertValue: s.insertValue !== s.name ? s.insertValue : undefined,
      appendSpace: false,
      type: s.type,
    };
  }

  const quote = activeToken?.quote;
  const plain = !s.pathy;
  const shouldEscape = Boolean(s.pathy || activeToken?.hasEscapeOrQuote);
  const preserveTilde = Boolean(activeToken?.leadingTildeUnquoted);
  const base = s.insertValue ?? s.name;

  let tabText: string;
  let enterText: string;
  if (s.isDirectory === true) {
    tabText = formatShellText(base, quote, false, true, preserveTilde);
    const trimmed = base.length > 1 && base.endsWith("/") ? base.slice(0, -1) : base;
    enterText = formatShellText(trimmed, quote, true, true, preserveTilde);
  } else {
    tabText = formatShellText(base, quote, true, shouldEscape, preserveTilde);
    enterText = tabText;
  }

  return {
    name: s.name,
    description: s.description ?? "",
    insertValue: tabText !== s.name ? tabText : undefined,
    commitValue: enterText !== tabText ? enterText : undefined,
    appendSpace: plain ? undefined : false,
    type: s.type,
  };
};

const complete = async (buffer: string, cwd: string): Promise<EngineResult> => {
  const blob = await getSuggestions(buffer, cwd, Shell.Zsh);
  if (blob == null) return empty;
  const suggestions: Choice[] = blob.suggestions
    .filter((s) => s.name.length > 0)
    .map((s) => toChoice(s, blob.activeToken));
  const replaceLength = blob.activeToken?.rawLength ?? 0;
  return { suggestions, replaceLength, query: blob.partialCmd ?? "", commandPath: blob.commandPath ?? [] };
};

const g = globalThis as unknown as {
  __orbe_buffer?: string;
  __orbe_cwd?: string;
  __orbe_result: string | null;
  __orbe_run: () => void;
};

g.__orbe_run = () => {
  g.__orbe_result = null;
  complete(g.__orbe_buffer ?? "", g.__orbe_cwd ?? "")
    .then((r) => {
      g.__orbe_result = JSON.stringify(r);
    })
    .catch(() => {
      g.__orbe_result = JSON.stringify(empty);
    });
};
