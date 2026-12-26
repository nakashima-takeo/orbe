// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.
//
// inshellisense `src/runtime/utils.ts` の trim・改変版。
// シェル実行（buildExecuteShellCommand / spawn）とパス検証（fs/path/os）の node 依存を、
// Swift 注入のネイティブ関数（src/native/exec）へ置き換える。引用・エスケープ系の純ロジックは残す。
import { CommandToken } from "./parser.js";
import { getPathSeparator, Shell } from "../utils/shell.js";
import { accessDir, executeShellCommand, homedir } from "../native/exec.js";
import { posixBasename, posixDirname, posixIsAbsolute, posixJoin } from "../utils/path.js";

// バックスラッシュエスケープを免れる安全な ASCII 文字。ここに無い ASCII は全て `\` を前置する。
// 非 ASCII（U+0080 以降）は zsh では通常の文字なのでそのまま通す。
const unescapedPathChar = /[A-Za-z0-9_\-./,:@+=]/;

const escapeChars = (text: string): string => {
  let escaped = "";
  for (const char of text) {
    if (char === "\n") {
      escaped += '"\n"';
      continue;
    }
    const isSafe = char.codePointAt(0)! >= 0x80 || unescapedPathChar.test(char);
    escaped += isSafe ? char : `\\${char}`;
  }
  return escaped;
};

const escapeUnquotedValue = (text: string, preserveLeadingTilde: boolean): string => {
  if (preserveLeadingTilde && (text === "~" || text.startsWith("~/"))) {
    return `~${escapeChars(text.slice(1))}`;
  }
  const escaped = escapeChars(text);
  return escaped.startsWith("=") ? `\\${escaped}` : escaped;
};

export const formatShellText = (
  text: string,
  quote: "'" | '"' | undefined,
  closeQuote: boolean,
  shouldEscapeUnquoted: boolean,
  preserveLeadingTilde: boolean,
): string => {
  if (quote === "'" || (quote === '"' && text.includes("!"))) {
    const body = text.replaceAll("'", "'\\''");
    return closeQuote ? `'${body}'` : `'${body}`;
  }
  if (quote === '"') {
    const body = text.replace(/[\\"$`]/g, "\\$&");
    return closeQuote ? `"${body}"` : `"${body}`;
  }
  return shouldEscapeUnquoted ? escapeUnquotedValue(text, preserveLeadingTilde) : text;
};

// figspec の generator が呼ぶシェル実行（Swift 経由）。
export const buildExecuteShellCommand = (_timeout?: number, _signal?: AbortSignal) => executeShellCommand;

// パス補完で token がディレクトリを指すとき、列挙すべき cwd を解決する。
// fs アクセスは native の accessDir 経由。
export const resolveCwd = async (
  cmdToken: CommandToken | undefined,
  cwd: string,
  shell: Shell,
  signal?: AbortSignal,
): Promise<{ cwd: string; pathy: boolean; complete: boolean }> => {
  if (cmdToken == null || cmdToken.complete) return { cwd, pathy: false, complete: false };
  const rawToken = cmdToken.token;
  const sep = getPathSeparator(shell);
  const isHomePath = cmdToken.leadingTildeUnquoted === true && (rawToken === "~" || rawToken.startsWith(`~${sep}`));
  if (isHomePath && rawToken === "~") return { cwd: homedir(), pathy: true, complete: false };
  if (isHomePath && rawToken === `~${sep}`) return { cwd: homedir(), pathy: true, complete: true };
  if (!rawToken.includes(sep)) return { cwd, pathy: false, complete: false };
  const tokenComplete = rawToken.endsWith(sep);
  const token = tokenComplete ? rawToken : posixDirname(rawToken);
  const home = homedir();
  const homeBase = home.endsWith(sep) ? home.slice(0, -1) : home;
  const resolvedCwd = posixIsAbsolute(token)
    ? token
    : isHomePath
      ? token === "~"
        ? home
        : `${homeBase}${token.slice(1)}`
      : posixJoin(cwd, token);
  try {
    signal?.throwIfAborted();
    await accessDir(resolvedCwd);
    return { cwd: resolvedCwd, pathy: true, complete: tokenComplete };
  } catch {
    const baselessCwd = resolvedCwd.substring(0, resolvedCwd.length - posixBasename(resolvedCwd).length);
    try {
      signal?.throwIfAborted();
      await accessDir(baselessCwd);
      return { cwd: baselessCwd, pathy: true, complete: tokenComplete };
    } catch {
      /* empty */
    }
    return { cwd, pathy: false, complete: false };
  }
};
