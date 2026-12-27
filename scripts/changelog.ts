// Collects docs/releases into the history shown by the update window.
// Run without arguments to write apps/pepehub/assets/changelog.json.
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export type ChangelogEntry = { version: string; date: string; notes: string };
const root = resolve(import.meta.dirname, "..");
const target = join(root, "apps", "pepehub", "assets", "changelog.json");

/** `RELEASE_03010.md` is 0.30.10: the middle number always has two digits.
 * `_SHORT` is the text for the update window when the full one is too long. */
export function releaseVersion(file: string): string | null {
  const match = /^RELEASE_(\d)(\d\d)(\d+)(?:_(?!SHORT)\w+)?\.md$/.exec(file);
  return match ? match.slice(1).map(Number).join(".") : null;
}

function added(path: string): string {
  const dates = execFileSync(
    "git",
    ["log", "--diff-filter=A", "--format=%as", "--", path],
    { cwd: root, encoding: "utf8" },
  );
  return dates.trim().split("\n").pop() || new Date().toLocaleDateString("sv");
}

export function changelog(known: ChangelogEntry[] = []): ChangelogEntry[] {
  const directory = join(root, "docs", "releases");
  const dates = new Map(known.map((entry) => [entry.version, entry.date]));
  const entries = readdirSync(directory).flatMap((file) => {
    const version = releaseVersion(file);
    if (!version) return [];
    const path = join(directory, file);
    const notes = readFileSync(path, "utf8")
      .replace(/^\uFEFF/, "").replace(/\r\n/g, "\n").trim();
    return [{ version, date: dates.get(version) ?? added(path), notes }];
  });
  const order = (value: string) =>
    value.split(".").reduce((sum, part) => sum * 1000 + Number(part), 0);
  return entries.sort((a, b) => order(b.version) - order(a.version));
}

export function savedChangelog(): ChangelogEntry[] {
  return existsSync(target) ? JSON.parse(readFileSync(target, "utf8")) : [];
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const entries = changelog(savedChangelog());
  // One release a line keeps differences readable.
  writeFileSync(target, `[\n${entries.map((e) => JSON.stringify(e)).join(",\n")}\n]\n`);
  console.log(`changelog.json: ${entries.length} versions, latest ${entries[0]?.version}`);
}
