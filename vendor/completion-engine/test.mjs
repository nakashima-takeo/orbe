import { build } from "esbuild";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const withfigBuildPath = path.join(here, "node_modules/@withfig/autocomplete/build/");
const resolveWithfigBuild = {
  name: "withfig-build",
  setup(b) {
    b.onResolve({ filter: /^@withfig\/autocomplete\/build\// }, (a) => ({
      path: path.join(withfigBuildPath, a.path.replace("@withfig/autocomplete/build/", "")),
    }));
  },
};

const tmpDir = mkdtempSync(path.join(os.tmpdir(), "orbe-completion-test-"));
const outFile = path.join(tmpDir, "completion.test.mjs");

try {
  await build({
    entryPoints: [path.join(here, "test/completion.test.ts")],
    outfile: outFile,
    bundle: true,
    format: "esm",
    platform: "node",
    packages: "external",
    plugins: [resolveWithfigBuild],
  });

  const result = spawnSync(process.execPath, ["--test", outFile], { stdio: "inherit" });
  process.exitCode = result.status ?? 1;
} finally {
  rmSync(tmpDir, { recursive: true, force: true });
}
