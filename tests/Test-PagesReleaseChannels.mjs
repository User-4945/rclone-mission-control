import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const html = fs.readFileSync(path.join(here, "..", "docs", "index.html"), "utf8");
const scriptMatch = html.match(/<script>([\s\S]*?)<\/script>/);
assert.ok(scriptMatch, "docs/index.html must contain the release-channel script block.");

function extractSource(source) {
  const start = source.indexOf("    function getExeSha256(");
  const end = source.indexOf("    const darkScreenshot =");
  assert.ok(start >= 0 && end > start, "Could not locate release channel functions in docs/index.html.");
  return source.slice(start, end);
}

const channelFunctionsSource = extractSource(scriptMatch[1]);

function createHarness(fetchImpl) {
  const makeEl = () => ({
    textContent: "",
    href: "",
    title: "",
    hidden: false,
    lastChild: { textContent: "" },
  });
  const elements = {
    stableVersion: makeEl(),
    stablePublished: makeEl(),
    stableDownload: makeEl(),
    stableNotes: makeEl(),
    stableZip: makeEl(),
    stableHash: makeEl(),
    previewVersion: makeEl(),
    previewPublished: makeEl(),
    previewDownload: makeEl(),
    previewNotes: makeEl(),
    previewZip: makeEl(),
    previewHash: makeEl(),
    heroStableLink: makeEl(),
    heroPreviewLink: makeEl(),
    announcementText: makeEl(),
    announcementLink: makeEl(),
    releaseStatus: makeEl(),
  };
  const context = {
    document: { getElementById: (id) => elements[id] || null },
    fetch: fetchImpl,
    releaseElements: {
      stable: {
        version: elements.stableVersion,
        published: elements.stablePublished,
        download: elements.stableDownload,
        notes: elements.stableNotes,
        zip: elements.stableZip,
        hash: elements.stableHash,
      },
      preview: {
        version: elements.previewVersion,
        published: elements.previewPublished,
        download: elements.previewDownload,
        notes: elements.previewNotes,
        zip: elements.previewZip,
        hash: elements.previewHash,
      },
    },
    releaseAsset: (release, pattern) =>
      (release.assets || []).find((asset) => pattern.test(asset.name)),
    Date,
    Promise,
    Error,
    Array,
    String,
  };
  vm.createContext(context);
  vm.runInContext(channelFunctionsSource, context);
  return { context, elements };
}

const apiExeHash = "a".repeat(64);
const notesExeHash = "b".repeat(64);
const notesZipHash = "c".repeat(64);

const stableRelease = {
  tag_name: "v0.1.2",
  draft: false,
  prerelease: false,
  published_at: "2026-12-20T08:25:58Z",
  html_url: "https://github.com/User-4945/rclone-mission-control/releases/tag/v0.1.2",
  body: `ZIP SHA-256: ${notesZipHash}\nSetup EXE SHA-256: ${notesExeHash}`,
  assets: [
    {
      name: "Rclone-Mission-Control-v0.1.2-Setup.exe",
      browser_download_url: "https://example.test/v0.1.2-Setup.exe",
      digest: `sha256:${apiExeHash}`,
    },
    {
      name: "Rclone-Mission-Control-v0.1.2.zip",
      browser_download_url: "https://example.test/v0.1.2.zip",
      digest: `sha256:${notesZipHash}`,
    },
  ],
};

const previewRelease = {
  tag_name: "v0.1.9-alpha.1",
  draft: false,
  prerelease: true,
  published_at: "2026-12-20T18:17:38Z",
  html_url: "https://github.com/User-4945/rclone-mission-control/releases/tag/v0.1.9-alpha.1",
  body: `ZIP checksum: ${notesZipHash}`,
  assets: [
    {
      name: "Rclone-Mission-Control-v0.1.9-alpha.1-Setup.exe",
      browser_download_url: "https://example.test/v0.1.9-alpha.1-Setup.exe",
    },
  ],
};

const okJson = (payload) => Promise.resolve({ ok: true, status: 200, json: async () => payload });
const failStatus = (status) => Promise.resolve({ ok: false, status, json: async () => ({}) });

// 1. Unit tests for getExeSha256 provenance & strict fallback
{
  const { context } = createHarness(() => failStatus(500));
  const fromApi = context.getExeSha256(stableRelease.assets[0], stableRelease.body);
  assert.deepEqual(
    { value: fromApi.value, source: fromApi.source },
    { value: apiExeHash.toUpperCase(), source: "api" },
    "assets[].digest must take precedence over release notes text."
  );

  const fromNotes = context.getExeSha256(
    { name: "Rclone-Mission-Control-v0.1.2-Setup.exe" },
    `ZIP: ${notesZipHash}\nEXE: ${notesExeHash}`
  );
  assert.deepEqual(
    { value: fromNotes.value, source: fromNotes.source },
    { value: notesExeHash.toUpperCase(), source: "notes" },
    "Fallback must match an explicit EXE/Setup line."
  );

  const zipOnly = context.getExeSha256(previewRelease.assets[0], previewRelease.body);
  assert.equal(zipOnly, null, "A ZIP-only hash in release notes must never be shown as EXE SHA-256.");

  const shortHex = context.getExeSha256(previewRelease.assets[0], "Setup EXE SHA-256: deadbeef");
  assert.equal(shortHex, null, "Invalid/short digests must be ignored.");
}

// 2. Both endpoints succeed
{
  const { context, elements } = createHarness((url) =>
    url.endsWith("/latest") ? okJson(stableRelease) : okJson([previewRelease, stableRelease])
  );
  await context.loadReleaseChannels();
  assert.equal(elements.stableVersion.textContent, "v0.1.2");
  assert.equal(elements.stableHash.textContent, `SHA-256 (EXE): ${apiExeHash.toUpperCase()}`);
  assert.equal(elements.stableHash.hidden, false);
  assert.equal(elements.previewVersion.textContent, "v0.1.9-alpha.1");
  assert.equal(elements.previewHash.hidden, true);
  assert.equal(elements.releaseStatus.textContent, "Stable and prerelease versions verified from GitHub Releases.");
}

// 3. /latest fails, list succeeds -> both still resolve independently
{
  const { context, elements } = createHarness((url) =>
    url.endsWith("/latest") ? failStatus(403) : okJson([previewRelease, stableRelease])
  );
  await context.loadReleaseChannels();
  assert.equal(elements.stableVersion.textContent, "v0.1.2");
  assert.equal(elements.previewVersion.textContent, "v0.1.9-alpha.1");
  assert.equal(elements.releaseStatus.textContent, "Stable and prerelease versions verified from GitHub Releases.");
}

// 4. List fails, /latest succeeds -> stable still renders
{
  const { context, elements } = createHarness((url) =>
    url.endsWith("/latest") ? okJson(stableRelease) : failStatus(500)
  );
  await context.loadReleaseChannels();
  assert.equal(elements.stableVersion.textContent, "v0.1.2");
  assert.equal(elements.previewVersion.textContent, "");
  assert.match(elements.releaseStatus.textContent, /Stable release verified/);
}

// 5. /latest fails, list has only prerelease -> preview still renders
{
  const { context, elements } = createHarness((url) =>
    url.endsWith("/latest") ? failStatus(404) : okJson([previewRelease])
  );
  await context.loadReleaseChannels();
  assert.equal(elements.stableVersion.textContent, "");
  assert.equal(elements.previewVersion.textContent, "v0.1.9-alpha.1");
  assert.match(elements.releaseStatus.textContent, /Prerelease verified/);
}

// 6. Both fail -> graceful fallback message
{
  const { context, elements } = createHarness(() => failStatus(503));
  await context.loadReleaseChannels();
  assert.match(elements.releaseStatus.textContent, /Live version lookup is unavailable/);
}

console.log("PASS: GitHub Pages independent channel loading and EXE SHA-256 provenance checks.");
