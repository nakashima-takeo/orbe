import assert from "node:assert/strict";
import { describe, it } from "node:test";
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

describe("completion engine", () => {
  it("completes escaped file paths with raw replaceLength", async () => {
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

    const plainInput = await runEngine("cat my", {
      readdir: () => [{ name: "my file.txt", isDirectory: false }],
    });
    assert.equal(findChoice(plainInput, "my file.txt").insertValue, "my\\ file.txt");
  });

  it("completes escaped folder paths and 2nd-level nested directories via logical paths", async () => {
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

    const trailingEscapedQuote = await runEngine("cd 'Bob'\\'", {
      exec: () => "Bob's dir/\n",
    });
    assert.equal(trailingEscapedQuote.replaceLength, 7);
    assert.equal(trailingEscapedQuote.query, "Bob'");
    assert.deepEqual(findChoice(trailingEscapedQuote, "Bob's dir"), {
      name: "Bob's dir",
      description: "",
      insertValue: "'Bob'\\''s dir/",
      commitValue: "'Bob'\\''s dir'",
      appendSpace: false,
      type: "folder",
    });
  });

  it("formats double-quoted files and folders with zsh escape rules", async () => {
    const specialName = 'a "b" $1 \\ `c` \\n.txt';
    const fileOut = await runEngine('cat "a \\"b\\" \\$1 \\\\ \\`c\\` \\n', {
      readdir: () => [{ name: specialName, isDirectory: false }],
    });
    assert.equal(fileOut.replaceLength, 24);
    assert.equal(fileOut.query, 'a "b" $1 \\ `c` \\n');
    assert.deepEqual(findChoice(fileOut, specialName), {
      name: specialName,
      description: "",
      insertValue: '"a \\"b\\" \\$1 \\\\ \\`c\\` \\\\n.txt"',
      appendSpace: false,
      type: "file",
    });

    const trailingBackslash = await runEngine('cat "price \\', {
      readdir: () => [{ name: "price $100.txt", isDirectory: false }],
    });
    assert.equal(trailingBackslash.replaceLength, 8);
    assert.equal(trailingBackslash.query, "price ");
    assert.equal(findChoice(trailingBackslash, "price $100.txt").insertValue, '"price \\$100.txt"');

    const folderOut = await runEngine('cd "work sp', {
      exec: () => "work space/\n",
    });
    assert.equal(folderOut.replaceLength, 8);
    assert.deepEqual(findChoice(folderOut, "work space"), {
      name: "work space",
      description: "",
      insertValue: '"work space/',
      commitValue: '"work space"',
      appendSpace: false,
      type: "folder",
    });
  });

  it("suppresses closed quotes and escaped command names without blocking following tokens", async () => {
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
      "cd 'Bob'\\'''",
      "\\ls",
      "'ls'",
    ]) {
      const out = await runEngine(input, bridge);
      assert.deepEqual(out.suggestions, [], `expected empty suggestions for: ${input}`);
      assert.equal(out.replaceLength, 0);
    }

    const afterClosedQuote = await runEngine("git commit -m 'fix' ");
    assert.deepEqual(afterClosedQuote.commandPath, ["git", "commit"]);
    assert.equal(afterClosedQuote.replaceLength, 0);
    assert.equal(findChoice(afterClosedQuote, "--amend").name, "--amend");

    const confirmedCommand = await runEngine("\\ls my\\ fi", {
      readdir: () => [{ name: "my file.txt", isDirectory: false }],
    });
    assert.deepEqual(confirmedCommand.commandPath, ["ls"]);
    assert.equal(findChoice(confirmedCommand, "my file.txt").insertValue, "my\\ file.txt");
  });

  it("falls back to unquoted escaping for compound words", async () => {
    const afterDouble = await runEngine('cat "a"b', {
      readdir: () => [{ name: "ab c.txt", isDirectory: false }],
    });
    assert.equal(afterDouble.replaceLength, 4);
    assert.equal(afterDouble.query, "ab");
    assert.deepEqual(findChoice(afterDouble, "ab c.txt"), {
      name: "ab c.txt",
      description: "",
      insertValue: "ab\\ c.txt",
      appendSpace: false,
      type: "file",
    });

    const afterSingle = await runEngine("cat 'a'b", {
      readdir: () => [{ name: "ab c.txt", isDirectory: false }],
    });
    assert.equal(afterSingle.replaceLength, 4);
    assert.equal(findChoice(afterSingle, "ab c.txt").insertValue, "ab\\ c.txt");

    const midQuote = await runEngine("cd /tmp/'work sp", {
      access: (p) => p === "/tmp",
      exec: () => "work space/\n",
    });
    assert.equal(midQuote.replaceLength, 13);
    assert.deepEqual(findChoice(midQuote, "work space"), {
      name: "work space",
      description: "",
      insertValue: "/tmp/work\\ space/",
      commitValue: "/tmp/work\\ space",
      appendSpace: false,
      type: "folder",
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

  it("handles home tilde expansion, nested home dirs, literal tilde, and leading equals", async () => {
    const accessed: string[] = [];
    const nestedHome = await runEngine("cd ~/my\\ dir/", {
      home: "/Users/tester",
      access: (p) => {
        accessed.push(p);
        return p === "/Users/tester/my dir/";
      },
      exec: () => "sub ~dir/\n",
    });
    assert.deepEqual(accessed, ["/Users/tester/my dir/"]);
    assert.equal(nestedHome.replaceLength, 10);
    assert.deepEqual(findChoice(nestedHome, "sub ~dir"), {
      name: "sub ~dir",
      description: "",
      insertValue: "~/my\\ dir/sub\\ \\~dir/",
      commitValue: "~/my\\ dir/sub\\ \\~dir",
      appendSpace: false,
      type: "folder",
    });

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

    const doubleQuotedTilde = await runEngine('cd "~/', {
      home: "/Users/tester",
      access: (p) => p === "/work/~/",
      exec: (_cmd, cwd) => (cwd === "/work/~/" ? "subdir/\n" : ""),
    });
    assert.deepEqual(findChoice(doubleQuotedTilde, "subdir"), {
      name: "subdir",
      description: "",
      insertValue: '"~/subdir/',
      commitValue: '"~/subdir"',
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

  it("handles backslash boundaries, command delimiters, line continuations, and emoji", async () => {
    const escapedBackslashThenSpace = await runEngine("cat a\\\\ my", {
      readdir: () => [{ name: "my.txt", isDirectory: false }],
    });
    assert.equal(escapedBackslashThenSpace.replaceLength, 2);
    assert.equal(escapedBackslashThenSpace.query, "my");
    assert.equal(findChoice(escapedBackslashThenSpace, "my.txt").name, "my.txt");

    const trailingBackslash = await runEngine("cat my\\", {
      readdir: () => [{ name: "my file.txt", isDirectory: false }],
    });
    assert.equal(trailingBackslash.replaceLength, 3);
    assert.equal(trailingBackslash.query, "my");
    assert.equal(findChoice(trailingBackslash, "my file.txt").insertValue, "my\\ file.txt");

    const escapedSemicolon = await runEngine("cat a\\;b", {
      readdir: () => [{ name: "a;b.txt", isDirectory: false }],
    });
    assert.equal(escapedSemicolon.replaceLength, 4);
    assert.equal(escapedSemicolon.query, "a;b");
    assert.equal(findChoice(escapedSemicolon, "a;b.txt").insertValue, "a\\;b.txt");

    const quotedDelimiter = await runEngine("cat 'a;b|c\nd", {
      readdir: () => [{ name: "a;b|c\nd.txt", isDirectory: false }],
    });
    assert.equal(quotedDelimiter.replaceLength, 8);
    assert.equal(findChoice(quotedDelimiter, "a;b|c\nd.txt").insertValue, "'a;b|c\nd.txt'");

    const afterNewline = await runEngine("echo a\ngit st");
    assert.deepEqual(afterNewline.commandPath, ["git"]);
    assert.equal(findChoice(afterNewline, "status").name, "status");

    const afterAndAnd = await runEngine("echo 'a;b' && cat f", {
      readdir: () => [{ name: "foo.txt", isDirectory: false }],
    });
    assert.deepEqual(afterAndAnd.commandPath, ["cat"]);
    assert.equal(findChoice(afterAndAnd, "foo.txt").name, "foo.txt");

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

    const contOutsideToken = await runEngine("cat \\\nfi", {
      readdir: () => [{ name: "file.txt", isDirectory: false }],
    });
    assert.equal(contOutsideToken.replaceLength, 2);
    assert.equal(contOutsideToken.query, "fi");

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
  });

  it("splits option equals only for unquoted options", async () => {
    const optEq = await runEngine("ls --color='au");
    assert.equal(optEq.replaceLength, 3);
    assert.equal(optEq.query, "au");
    assert.equal(findChoice(optEq, "auto").insertValue, "'auto'");
    assert.equal(findChoice(optEq, "auto").appendSpace, undefined);

    const emptyOptValue = await runEngine("ls --color= -l");
    assert.equal(emptyOptValue.replaceLength, 2);
    assert.equal(findChoice(emptyOptValue, "-l").type, "option");

    const dashValueWithEquals = await runEngine("git commit --author=-a=b");
    assert.equal(dashValueWithEquals.replaceLength, 4);
    assert.equal(dashValueWithEquals.query, "-a=b");

    const plainEqualsFile = await runEngine("cat a=b", {
      readdir: () => [{ name: "a=b.txt", isDirectory: false }],
    });
    assert.equal(plainEqualsFile.replaceLength, 3);
    assert.equal(plainEqualsFile.query, "a=b");
    assert.equal(findChoice(plainEqualsFile, "a=b.txt").name, "a=b.txt");

    const quotedEqualsPath = await runEngine("cat '/tmp/a=b", {
      access: (p) => p === "/tmp",
      readdir: () => [{ name: "a=b.txt", isDirectory: false }],
    });
    assert.equal(quotedEqualsPath.replaceLength, 9);
    assert.equal(quotedEqualsPath.query, "a=b");
    assert.equal(findChoice(quotedEqualsPath, "a=b.txt").insertValue, "'/tmp/a=b.txt'");
  });
});
