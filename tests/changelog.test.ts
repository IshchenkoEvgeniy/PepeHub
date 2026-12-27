import assert from "node:assert/strict";
import { test } from "node:test";
import { changelog, releaseVersion, savedChangelog } from "../scripts/changelog.ts";

test("release files name their version", () => {
  assert.equal(releaseVersion("RELEASE_0430.md"), "0.43.0");
  assert.equal(releaseVersion("RELEASE_03010.md"), "0.30.10");
  assert.equal(releaseVersion("RELEASE_0210_UPDATES.md"), "0.21.0");
  assert.equal(releaseVersion("RELEASE_0440_SHORT.md"), null);
  assert.equal(releaseVersion("README.md"), null);
});

test("the app has the history of every release, newest first", () => {
  const saved = savedChangelog();
  assert.ok(saved.length > 100);
  // After editing docs/releases run: node scripts/changelog.ts
  assert.deepEqual(saved, changelog(saved));
});
