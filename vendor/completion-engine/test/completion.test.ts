import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { parseCommand } from "../src/runtime/parser.js";
import { escapeUnquotedValue, formatShellText, resolveCwd } from "../src/runtime/utils.js";
import { Shell } from "../src/utils/shell.js";
import "../src/engine.js";

type BridgeState = {
  exec?: (command: string, cwd: string) => string;
  access?: (path: string) => boolean;
  readdir?: (dir: string) => { name: string; isDirectory: boolean }[];
  home?: string;
};

type EngineChoice = {
  name: string;
  description: string;
  insertValue?: string;
  commitValue?: string;
  appendSpace?: boolean;
  type?: string;
};

type EngineOutput = {
  suggestions: EngineChoice[];
  replaceLength: number;
  query: string;
  commandPath: string[];
};

const g = globalThis as unknown as {
  __orbe_exec?: (command: string, cwd: string) => string;
  __orbe_access?: (path: string) => boolean;
  __orbe_readdir?: (dir: string) => { name: string; isDirectory: boolean }[];
  __orbe_home?: string;
  __orbe_buffer?: string;
  __orbe_cwd?: string;
  __orbe_result: string | null;
  __orbe_run: () => void;
};

const withBridge = async <T>(bridge: BridgeState, fn: () => Promise<T>): Promise<T> => {
  const prev = {
    exec: g.__orbe_exec,
    access: g.__orbe_access,
    readdir: g.__orbe_readdir,
    home: g.__orbe_home,
  };
  g.__orbe_exec = bridge.exec ?? (() => "");
  g.__orbe_access = bridge.access ?? (() => true);
  g.__orbe_readdir = bridge.readdir ?? (() => []);
  g.__orbe_home = bridge.home ?? "/Users/tester";
  try {
    return await fn();
  } finally {
    g.__orbe_exec = prev.exec;
    g.__orbe_access = prev.access;
    g.__orbe_readdir = prev.readdir;
    g.__orbe_home = prev.home;
  }
};

const runEngine = async (buffer: string, bridge: BridgeState = {}, cwd = "/work"): Promise<EngineOutput> =>
  withBridge(bridge, async () => {
    g.__orbe_buffer = buffer;
    g.__orbe_cwd = cwd;
    g.__orbe_run();
    await new Promise((resolve) => setImmediate(resolve));
    assert.ok(g.__orbe_result != null, "__orbe_result should be populated");
    return JSON.parse(g.__orbe_result) as EngineOutput;
  });

const findChoice = (output: EngineOutput, name: string): EngineChoice => {
  const hit = output.suggestions.find((s) => s.name === name);
  assert.ok(hit, `expected suggestion "${name}" in [${output.suggestions.map((s) => s.name).join(", ")}]`);
  return hit;
};

describe("parseCommand", () => {
  it("parses unquoted backslash escapes and preserves rawLength", () => {
    const tokens = parseCommand("cat my\\ fi", Shell.Zsh);
    assert.deepEqual(tokens, [
      { token: "cat", rawLength: 3, complete: true, isOption: false },
      { token: "my fi", rawLength: 6, complete: false, isOption: false, hasEscapeOrQuote: true },
    ]);
  });

  it("handles escaped backslash before whitespace and trailing backslash", () => {
    const completed = parseCommand("cat a\\\\ b", Shell.Zsh);
    assert.deepEqual(completed, [
      { token: "cat", rawLength: 3, complete: true, isOption: false },
      { token: "a\\", rawLength: 3, complete: true, isOption: false, hasEscapeOrQuote: true },
      { token: "b", rawLength: 1, complete: false, isOption: false },
    ]);

    const trailing = parseCommand("cat my\\", Shell.Zsh);
    assert.deepEqual(trailing.at(-1), {
      token: "my",
      rawLength: 3,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
    });
  });

  it("parses single quotes, closedQuote, and apostrophe escape chains", () => {
    assert.deepEqual(parseCommand("cd 'work sp", Shell.Zsh).at(-1), {
      token: "work sp",
      rawLength: 8,
      complete: false,
      isOption: false,
      quote: "'",
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cd '/tmp/plain'", Shell.Zsh).at(-1), {
      token: "/tmp/plain",
      rawLength: 12,
      complete: false,
      isOption: false,
      quote: "'",
      closedQuote: true,
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cd 'Bob'\\''s dir/", Shell.Zsh).at(-1), {
      token: "Bob's dir/",
      rawLength: 14,
      complete: false,
      isOption: false,
      quote: "'",
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cd 'Bob'\\'", Shell.Zsh).at(-1), {
      token: "Bob'",
      rawLength: 7,
      complete: false,
      isOption: false,
      quote: "'",
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cd 'Bob'\\'''", Shell.Zsh).at(-1), {
      token: "Bob'",
      rawLength: 9,
      complete: false,
      isOption: false,
      quote: "'",
      closedQuote: true,
      hasEscapeOrQuote: true,
    });
  });

  it("parses double quotes with zsh 4-char unescape rules", () => {
    assert.deepEqual(parseCommand('cat "price \\$100 \\"a\\" \\\\ \\n', Shell.Zsh).at(-1), {
      token: 'price $100 "a" \\ \\n',
      rawLength: 24,
      complete: false,
      isOption: false,
      quote: '"',
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand('cd "/tmp/plain/"', Shell.Zsh).at(-1), {
      token: "/tmp/plain/",
      rawLength: 13,
      complete: false,
      isOption: false,
      quote: '"',
      closedQuote: true,
      hasEscapeOrQuote: true,
    });
  });

  it("clears quote style on compound words while keeping logical value", () => {
    assert.deepEqual(parseCommand("cd /tmp/'work sp", Shell.Zsh).at(-1), {
      token: "/tmp/work sp",
      rawLength: 13,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand('cd "a"b', Shell.Zsh).at(-1), {
      token: "ab",
      rawLength: 4,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cd ~/'work sp", Shell.Zsh).at(-1), {
      token: "~/work sp",
      rawLength: 10,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
      leadingTildeUnquoted: true,
    });
  });

  it("tracks leadingTildeUnquoted only for unquoted unescaped leading tilde", () => {
    assert.equal(parseCommand("cd ~/", Shell.Zsh).at(-1)?.leadingTildeUnquoted, true);
    assert.equal(parseCommand("rm \\~", Shell.Zsh).at(-1)?.leadingTildeUnquoted, undefined);
    assert.equal(parseCommand("cd '~/", Shell.Zsh).at(-1)?.leadingTildeUnquoted, undefined);
    assert.equal(parseCommand('cd "~/', Shell.Zsh).at(-1)?.leadingTildeUnquoted, undefined);
  });

  it("splits option=value only for unquoted options", () => {
    assert.deepEqual(parseCommand("git commit --author='John D", Shell.Zsh), [
      { token: "git", rawLength: 3, complete: true, isOption: false },
      { token: "commit", rawLength: 6, complete: true, isOption: false },
      { token: "--author", rawLength: 8, complete: true, isOption: true },
      { token: "John D", rawLength: 7, complete: false, isOption: false, quote: "'", hasEscapeOrQuote: true },
    ]);

    assert.deepEqual(parseCommand("git commit --author= -m", Shell.Zsh), [
      { token: "git", rawLength: 3, complete: true, isOption: false },
      { token: "commit", rawLength: 6, complete: true, isOption: false },
      { token: "--author", rawLength: 8, complete: true, isOption: true },
      { token: "", rawLength: 0, complete: true, isOption: false },
      { token: "-m", rawLength: 2, complete: false, isOption: true },
    ]);

    assert.equal(parseCommand("cd '/tmp/a=b'", Shell.Zsh).length, 2);
    assert.equal(parseCommand("cat a=b", Shell.Zsh).length, 2);
    assert.deepEqual(parseCommand("git --flag=-x", Shell.Zsh).at(-1), {
      token: "-x",
      rawLength: 2,
      complete: false,
      isOption: false,
    });
  });

  it("handles line continuations and command delimiters outside quotes", () => {
    assert.deepEqual(parseCommand("cat my\\\nfi", Shell.Zsh).at(-1), {
      token: "myfi",
      rawLength: 6,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand('cat "my\\\nfi', Shell.Zsh).at(-1), {
      token: "myfi",
      rawLength: 7,
      complete: false,
      isOption: false,
      quote: '"',
      hasEscapeOrQuote: true,
    });

    assert.deepEqual(parseCommand("cat \\\nfi", Shell.Zsh), [
      { token: "cat", rawLength: 3, complete: true, isOption: false },
      { token: "fi", rawLength: 2, complete: false, isOption: false },
    ]);

    assert.deepEqual(parseCommand("echo a\ngit st", Shell.Zsh), [
      { token: "git", rawLength: 3, complete: true, isOption: false },
      { token: "st", rawLength: 2, complete: false, isOption: false },
    ]);

    assert.deepEqual(parseCommand("echo 'a;b|c\nd' && ls x", Shell.Zsh), [
      { token: "ls", rawLength: 2, complete: true, isOption: false },
      { token: "x", rawLength: 1, complete: false, isOption: false },
    ]);

    assert.deepEqual(parseCommand("cat a\\;b", Shell.Zsh).at(-1), {
      token: "a;b",
      rawLength: 4,
      complete: false,
      isOption: false,
      hasEscapeOrQuote: true,
    });
  });

  it("counts rawLength in Unicode code points for surrogate-pair emoji", () => {
    const token = parseCommand("cat '🚀 a", Shell.Zsh).at(-1);
    assert.equal(token?.token, "🚀 a");
    assert.equal(token?.rawLength, 4);
  });
});

describe("escapeUnquotedValue and formatShellText", () => {
  it("escapes metacharacters, tilde, and leading equals", () => {
    assert.equal(escapeUnquotedValue("my file.txt"), "my\\ file.txt");
    assert.equal(escapeUnquotedValue("$(id).txt"), "\\$\\(id\\).txt");
    assert.equal(escapeUnquotedValue("~"), "\\~");
    assert.equal(escapeUnquotedValue("~/foo"), "\\~/foo");
    assert.equal(escapeUnquotedValue("~", true), "~");
    assert.equal(escapeUnquotedValue("~/my ~file", true), "~/my\\ \\~file");
    assert.equal(escapeUnquotedValue("=foo"), "\\=foo");
    assert.equal(escapeUnquotedValue("a=b"), "a=b");
    assert.equal(escapeUnquotedValue("日本語 🚀.txt"), "日本語\\ 🚀.txt");
  });

  it("formats single-quoted, double-quoted, and unquoted shell text", () => {
    assert.equal(formatShellText("Bob's dir/", "'", false, true, false), "'Bob'\\''s dir/");
    assert.equal(formatShellText("Bob's dir", "'", true, true, false), "'Bob'\\''s dir'");
    assert.equal(formatShellText('price $100 "a" `b`\\c', '"', true, true, false), '"price \\$100 \\"a\\" \\`b\\`\\\\c"');
    assert.equal(formatShellText("work space/", '"', false, true, false), '"work space/');
    assert.equal(formatShellText("from sources", undefined, true, false, false), "from sources");
    assert.equal(formatShellText("*", undefined, true, false, false), "*");
  });
});

describe("resolveCwd", () => {
  it("checks logical directory paths without re-escaping spaces", async () => {
    const seen: string[] = [];
    const token = parseCommand("cd /tmp/a\\ b\\ c/", Shell.Zsh).at(-1);
    const res = await withBridge(
      {
        access: (p) => {
          seen.push(p);
          return p === "/tmp/a b c/";
        },
      },
      () => resolveCwd(token, "/work", Shell.Zsh),
    );
    assert.deepEqual(seen, ["/tmp/a b c/"]);
    assert.deepEqual(res, { cwd: "/tmp/a b c/", pathy: true, complete: true });
  });

  it("expands home only when leadingTildeUnquoted is true", async () => {
    const seen: string[] = [];
    const unquoted = parseCommand("cd ~/my\\ dir/", Shell.Zsh).at(-1);
    const quoted = parseCommand("cd '~/my dir/", Shell.Zsh).at(-1);

    const resUnquoted = await withBridge(
      {
        home: "/Users/tester",
        access: (p) => {
          seen.push(p);
          return true;
        },
      },
      () => resolveCwd(unquoted, "/work", Shell.Zsh),
    );
    assert.equal(resUnquoted.cwd, "/Users/tester/my dir/");

    const resQuoted = await withBridge(
      {
        home: "/Users/tester",
        access: (p) => {
          seen.push(p);
          return true;
        },
      },
      () => resolveCwd(quoted, "/work", Shell.Zsh),
    );
    assert.equal(resQuoted.cwd, "/work/~/my dir/");
    assert.deepEqual(seen, ["/Users/tester/my dir/", "/work/~/my dir/"]);
  });
});

describe("engine end-to-end completion", () => {
  it("completes escaped file path with raw replaceLength", async () => {
    const out = await runEngine("cat my\\ fi", {
      readdir: () => [{ name: "my file.txt", isDirectory: false }],
    });
    assert.equal(out.replaceLength, 6);
    assert.equal(out.query, "my fi");
    assert.deepEqual(findChoice(out, "my file.txt"), {
      name: "my file.txt",
      description: "",
      insertValue: "my\\ file.txt",
      appendSpace: false,
      type: "file",
    });
  });

  it("completes escaped folder path and 2nd-level nested directory", async () => {
    const first = await runEngine("cd /tmp/a\\ b\\ c", {
      access: (p) => p === "/tmp",
      exec: (_cmd, cwd) => (cwd === "/tmp/" || cwd === "/tmp" ? "a b c/\n" : ""),
    });
    assert.equal(first.replaceLength, 12);
    assert.equal(first.query, "a b c");
    assert.deepEqual(findChoice(first, "a b c"), {
      name: "a b c",
      description: "",
      insertValue: "/tmp/a\\ b\\ c/",
      commitValue: "/tmp/a\\ b\\ c",
      appendSpace: false,
      type: "folder",
    });

    const accessed: string[] = [];
    const execCwds: string[] = [];
    const second = await runEngine("cd /tmp/a\\ b\\ c/", {
      access: (p) => {
        accessed.push(p);
        return p === "/tmp/a b c/";
      },
      exec: (_cmd, cwd) => {
        execCwds.push(cwd);
        return "inner dir/\n";
      },
    });
    assert.deepEqual(accessed, ["/tmp/a b c/"]);
    assert.equal(execCwds[0], "/tmp/a b c/");
    assert.equal(second.replaceLength, 13);
    assert.equal(second.query, "");
    assert.deepEqual(findChoice(second, "inner dir"), {
      name: "inner dir",
      description: "",
      insertValue: "/tmp/a\\ b\\ c/inner\\ dir/",
      commitValue: "/tmp/a\\ b\\ c/inner\\ dir",
      appendSpace: false,
      type: "folder",
    });
  });

  it("suppresses completion for closed-quote tokens and escaped unconfirmed command names", async () => {
    const bridge: BridgeState = {
      access: () => true,
      exec: () => "plain/\nplain2/\n",
      readdir: () => [{ name: "plain", isDirectory: true }],
    };
    for (const input of [
      "cd '/tmp/plain'",
      "cd '/tmp/plain/'",
      'cd "/tmp/plain"',
      'cd "/tmp/plain/"',
      "cd ''",
      'cd ""',
      "\\ls",
      "'ls'",
    ]) {
      const out = await runEngine(input, bridge);
      assert.deepEqual(out.suggestions, [], `expected empty suggestions for: ${input}`);
      assert.equal(out.replaceLength, 0);
    }

    const confirmed = await runEngine("\\ls my\\ fi", {
      readdir: () => [{ name: "my file.txt", isDirectory: false }],
    });
    assert.deepEqual(confirmed.commandPath, ["ls"]);
    assert.equal(findChoice(confirmed, "my file.txt").insertValue, "my\\ file.txt");
  });

  it("formats open single-quoted paths, nested levels, and apostrophe chains", async () => {
    const abs = await runEngine("cd '/tmp/pl", {
      access: (p) => p === "/tmp",
      exec: () => "plain/\n",
    });
    assert.equal(abs.replaceLength, 8);
    assert.equal(abs.query, "pl");
    assert.deepEqual(findChoice(abs, "plain"), {
      name: "plain",
      description: "",
      insertValue: "'/tmp/plain/",
      commitValue: "'/tmp/plain'",
      appendSpace: false,
      type: "folder",
    });

    const rel = await runEngine("cd 'work sp", {
      exec: () => "work space/\n",
    });
    assert.equal(rel.replaceLength, 8);
    assert.deepEqual(findChoice(rel, "work space"), {
      name: "work space",
      description: "",
      insertValue: "'work space/",
      commitValue: "'work space'",
      appendSpace: false,
      type: "folder",
    });

    const nested = await runEngine("cd 'Bob'\\''s dir/", {
      access: (p) => p === "/work/Bob's dir/",
      exec: () => "child dir/\n",
    });
    assert.equal(nested.replaceLength, 14);
    assert.deepEqual(findChoice(nested, "child dir"), {
      name: "child dir",
      description: "",
      insertValue: "'Bob'\\''s dir/child dir/",
      commitValue: "'Bob'\\''s dir/child dir'",
      appendSpace: false,
      type: "folder",
    });
  });

  it("formats double-quoted files with special characters", async () => {
    const out = await runEngine('cat "price ', {
      readdir: () => [{ name: "price $100.txt", isDirectory: false }],
    });
    assert.equal(out.replaceLength, 7);
    assert.deepEqual(findChoice(out, "price $100.txt"), {
      name: "price $100.txt",
      description: "",
      insertValue: '"price \\$100.txt"',
      appendSpace: false,
      type: "file",
    });
  });

  it("keeps appendSpace true for plain dynamic choices even when quoted or escaped", async () => {
    const branch = await runEngine("git switch 'feat", {
      exec: () => "* main\n  feature-x\n",
    });
    assert.equal(branch.replaceLength, 5);
    assert.deepEqual(findChoice(branch, "feature-x"), {
      name: "feature-x",
      description: "Branch",
      insertValue: "'feature-x'",
    });

    const gitAdd = await runEngine("git add my\\ fi", {
      exec: () => '?? "my file.txt"\n',
    });
    assert.equal(gitAdd.replaceLength, 6);
    assert.deepEqual(findChoice(gitAdd, "my file.txt"), {
      name: "my file.txt",
      description: "Changed file",
      insertValue: "my\\ file.txt",
    });
  });

  it("preserves unescaped non-path specs on plain input", async () => {
    const wildcard = await runEngine("git add ", {
      exec: () => " M src/a.ts\n M src/b.ts\n M README.md\n",
    });
    const star = findChoice(wildcard, "src/*");
    assert.equal(star.insertValue, undefined);
    assert.equal(star.appendSpace, undefined);

    const yarn = await runEngine("yarn set version fr");
    const fromSources = findChoice(yarn, "from-sources");
    assert.equal(fromSources.insertValue, "from sources");
    assert.equal(fromSources.appendSpace, false);
  });

  it("handles multiline continuations, option equals with quotes, and emoji rawLength", async () => {
    const contUnquoted = await runEngine("cat my\\\nfi", {
      readdir: () => [{ name: "myfile.txt", isDirectory: false }],
    });
    assert.equal(contUnquoted.replaceLength, 6);
    assert.equal(contUnquoted.query, "myfi");
    assert.deepEqual(findChoice(contUnquoted, "myfile.txt"), {
      name: "myfile.txt",
      description: "",
      appendSpace: false,
      type: "file",
    });

    const contDouble = await runEngine('cat "my\\\nfi', {
      readdir: () => [{ name: "myfile.txt", isDirectory: false }],
    });
    assert.equal(contDouble.replaceLength, 7);
    assert.equal(contDouble.query, "myfi");
    assert.equal(findChoice(contDouble, "myfile.txt").insertValue, '"myfile.txt"');

    const emoji = await runEngine("cat '🚀 a", {
      readdir: () => [{ name: "🚀 app.txt", isDirectory: false }],
    });
    assert.equal(emoji.replaceLength, 4);
    assert.equal(emoji.query, "🚀 a");
    assert.equal(findChoice(emoji, "🚀 app.txt").insertValue, "'🚀 app.txt'");

    const optEq = await runEngine("ls --color='au");
    assert.equal(optEq.replaceLength, 3);
    assert.equal(optEq.query, "au");
    assert.equal(findChoice(optEq, "auto").insertValue, "'auto'");
    assert.equal(findChoice(optEq, "auto").appendSpace, undefined);
  });

  it("handles home tilde vs literal tilde and leading equals safely", async () => {
    const homeCompound = await runEngine("cd ~/'work sp", {
      home: "/Users/tester",
      access: (p) => p === "/Users/tester",
      exec: () => "work space/\n",
    });
    assert.equal(homeCompound.replaceLength, 10);
    assert.deepEqual(findChoice(homeCompound, "work space"), {
      name: "work space",
      description: "",
      insertValue: "~/work\\ space/",
      commitValue: "~/work\\ space",
      appendSpace: false,
      type: "folder",
    });

    const literalTildeFile = await runEngine("rm \\~", {
      readdir: (dir) => (dir === "/work" ? [{ name: "~", isDirectory: false }] : []),
    });
    assert.equal(literalTildeFile.replaceLength, 2);
    assert.deepEqual(findChoice(literalTildeFile, "~"), {
      name: "~",
      description: "",
      insertValue: "\\~",
      appendSpace: false,
      type: "file",
    });

    const literalTildeDir = await runEngine("rm \\~", {
      readdir: (dir) => (dir === "/work" ? [{ name: "~", isDirectory: true }] : []),
    });
    assert.deepEqual(findChoice(literalTildeDir, "~"), {
      name: "~",
      description: "",
      insertValue: "\\~/",
      commitValue: "\\~",
      appendSpace: false,
      type: "folder",
    });

    const leadingEq = await runEngine("cat =f", {
      readdir: () => [{ name: "=foo", isDirectory: false }],
    });
    assert.equal(findChoice(leadingEq, "=foo").insertValue, "\\=foo");

    const homeTilde = await runEngine("cd ~", {
      home: "/Users/tester",
      exec: () => "",
    });
    assert.deepEqual(findChoice(homeTilde, "~"), {
      name: "~",
      description: "Switch to the home directory",
      insertValue: "~/",
      commitValue: "~",
      appendSpace: false,
    });

    const quotedTilde = await runEngine("cd '~/", {
      home: "/Users/tester",
      access: (p) => p === "/work/~/",
      exec: (_cmd, cwd) => (cwd === "/work/~/" ? "subdir/\n" : ""),
    });
    assert.deepEqual(findChoice(quotedTilde, "subdir"), {
      name: "subdir",
      description: "",
      insertValue: "'~/subdir/",
      commitValue: "'~/subdir'",
      appendSpace: false,
      type: "folder",
    });

    const homeFilter = await runEngine("rm ~/", {
      home: "/Users/tester",
      readdir: () => [
        { name: "~", isDirectory: true },
        { name: "note.txt", isDirectory: false },
      ],
    });
    assert.equal(homeFilter.suggestions.some((s) => s.name === "~"), false);
    assert.equal(findChoice(homeFilter, "note.txt").insertValue, "~/note.txt");
  });
});
