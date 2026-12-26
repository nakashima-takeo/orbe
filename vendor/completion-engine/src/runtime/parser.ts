// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

import { Shell } from "../utils/shell.js";

export type CommandToken = {
  token: string;
  rawLength: number;
  complete: boolean;
  isOption: boolean;
  quote?: "'" | '"';
  closedQuote?: boolean;
  hasEscapeOrQuote?: boolean;
  leadingTildeUnquoted?: boolean;
  isPersistent?: boolean;
  isPath?: boolean;
  isPathComplete?: boolean;
};

const spaceRegex = /[ \t]/;

export const parseCommand = (command: string, _shell: Shell): CommandToken[] => {
  let tokens: CommandToken[] = [];
  let inToken = false;
  let startIdx = 0;
  let logical = "";
  let isOption = false;
  let quote: "'" | '"' | undefined;
  let closedQuote = false;
  let hasEscapeOrQuote = false;
  let leadingTildeUnquoted = false;
  let mode: "unquoted" | "single" | "double" = "unquoted";
  let afterSingleClose = false;
  let afterEscapedSingleQuote = false;
  let afterOptionEquals = false;

  const resetToken = () => {
    inToken = false;
    startIdx = 0;
    logical = "";
    isOption = false;
    quote = undefined;
    closedQuote = false;
    hasEscapeOrQuote = false;
    leadingTildeUnquoted = false;
    mode = "unquoted";
    afterSingleClose = false;
    afterEscapedSingleQuote = false;
  };

  const resetAll = () => {
    tokens = [];
    resetToken();
    afterOptionEquals = false;
  };

  const emitToken = (endIdx: number, complete: boolean) => {
    const tok: CommandToken = {
      token: logical,
      rawLength: [...command.slice(startIdx, endIdx)].length,
      complete,
      isOption,
    };
    if (quote !== undefined) tok.quote = quote;
    if (closedQuote) tok.closedQuote = true;
    if (hasEscapeOrQuote) tok.hasEscapeOrQuote = true;
    if (leadingTildeUnquoted) tok.leadingTildeUnquoted = true;
    tokens.push(tok);
    resetToken();
  };

  let i = 0;
  while (i < command.length) {
    const ch = command[i];

    if (mode === "single") {
      if (ch === "'") {
        mode = "unquoted";
        closedQuote = true;
        afterSingleClose = quote === "'";
        i += 1;
      } else {
        const cp = command.codePointAt(i)!;
        const step = cp > 0xffff ? 2 : 1;
        logical += command.slice(i, i + step);
        i += step;
      }
      continue;
    }

    if (mode === "double") {
      if (ch === '"') {
        mode = "unquoted";
        closedQuote = true;
        i += 1;
      } else if (ch === "\\") {
        if (i + 1 >= command.length) {
          i += 1;
        } else if (command[i + 1] === "\n") {
          i += 2;
        } else if (command[i + 1] === "\r" && command[i + 2] === "\n") {
          i += 3;
        } else {
          const next = command[i + 1];
          if (next === '"' || next === "\\" || next === "$" || next === "`") {
            logical += next;
            i += 2;
          } else {
            const nextCp = command.codePointAt(i + 1)!;
            const nextStep = nextCp > 0xffff ? 2 : 1;
            logical += `\\${command.slice(i + 1, i + 1 + nextStep)}`;
            i += 1 + nextStep;
          }
        }
      } else {
        const cp = command.codePointAt(i)!;
        const step = cp > 0xffff ? 2 : 1;
        logical += command.slice(i, i + step);
        i += step;
      }
      continue;
    }

    if (ch === "\\" && (command[i + 1] === "\n" || (command[i + 1] === "\r" && command[i + 2] === "\n"))) {
      if (inToken) {
        closedQuote = false;
        quote = undefined;
        afterSingleClose = false;
        afterEscapedSingleQuote = false;
        hasEscapeOrQuote = true;
      }
      i += command[i + 1] === "\r" ? 3 : 2;
      continue;
    }

    if (ch === "\n" || ch === ";") {
      resetAll();
      i += 1;
      continue;
    }
    if (ch === "|") {
      resetAll();
      i += command[i + 1] === "|" ? 2 : 1;
      continue;
    }
    if (ch === "&" && command[i + 1] === "&") {
      resetAll();
      i += 2;
      continue;
    }

    if (spaceRegex.test(ch)) {
      if (inToken) {
        emitToken(i, true);
      } else if (afterOptionEquals) {
        startIdx = i;
        emitToken(i, true);
      }
      afterOptionEquals = false;
      i += 1;
      continue;
    }

    if (inToken && isOption && ch === "=") {
      emitToken(i, true);
      afterOptionEquals = true;
      i += 1;
      continue;
    }

    if (ch === "'") {
      if (!inToken) {
        inToken = true;
        startIdx = i;
        isOption = false;
        afterOptionEquals = false;
        quote = "'";
      } else {
        closedQuote = false;
        if (afterEscapedSingleQuote) {
          afterEscapedSingleQuote = false;
        } else {
          quote = undefined;
          afterSingleClose = false;
        }
      }
      hasEscapeOrQuote = true;
      mode = "single";
      i += 1;
      continue;
    }

    if (ch === '"') {
      if (!inToken) {
        inToken = true;
        startIdx = i;
        isOption = false;
        afterOptionEquals = false;
        quote = '"';
      } else {
        closedQuote = false;
        quote = undefined;
        afterSingleClose = false;
        afterEscapedSingleQuote = false;
      }
      hasEscapeOrQuote = true;
      mode = "double";
      i += 1;
      continue;
    }

    if (ch === "\\") {
      if (!inToken) {
        inToken = true;
        startIdx = i;
        isOption = false;
        afterOptionEquals = false;
      } else {
        closedQuote = false;
        if (afterSingleClose && command[i + 1] === "'") {
          afterSingleClose = false;
          afterEscapedSingleQuote = true;
        } else {
          quote = undefined;
          afterSingleClose = false;
          afterEscapedSingleQuote = false;
        }
      }
      hasEscapeOrQuote = true;
      if (i + 1 >= command.length) {
        i += 1;
      } else {
        const nextCp = command.codePointAt(i + 1)!;
        const nextStep = nextCp > 0xffff ? 2 : 1;
        logical += command.slice(i + 1, i + 1 + nextStep);
        i += 1 + nextStep;
      }
      continue;
    }

    const cp = command.codePointAt(i)!;
    const step = cp > 0xffff ? 2 : 1;
    const glyph = command.slice(i, i + step);
    if (!inToken) {
      inToken = true;
      startIdx = i;
      isOption = !afterOptionEquals && glyph === "-";
      leadingTildeUnquoted = glyph === "~";
      afterOptionEquals = false;
    } else {
      closedQuote = false;
      quote = undefined;
      afterSingleClose = false;
      afterEscapedSingleQuote = false;
    }
    logical += glyph;
    i += step;
  }

  if (inToken) {
    emitToken(command.length, false);
  }

  return tokens;
};
