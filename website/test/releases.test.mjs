import assert from "node:assert/strict";
import { test } from "node:test";
import { releasesUrl, selectDownload } from "../src/releases.mjs";

function asset(version, name, overrides = {}) {
  return {
    name,
    state: "uploaded",
    size: 36_000_000,
    browser_download_url: `${releasesUrl}/download/v${version}/${name}`,
    ...overrides,
  };
}

function diskImage(version, mode, overrides) {
  return asset(version, `Vela-${version}-macOS-arm64-${mode}.dmg`, overrides);
}

test("selects the newest eligible signed DMG and its matching checksums", () => {
  const checksum = asset("1.1.0", "SHA256SUMS-locally-signed");
  const signed = diskImage("1.1.0", "locally-signed");

  assert.deepEqual(selectDownload([
    { tag_name: "v1.3.0", draft: true, assets: [diskImage("1.3.0", "signed")] },
    { tag_name: "v1.2.0", assets: [diskImage("1.2.0", "unsigned")] },
    { tag_name: "v1.1.0", assets: [diskImage("1.1.0", "unsigned"), signed, checksum] },
    { tag_name: "v1.0.0", assets: [diskImage("1.0.0", "signed")] },
  ]), {
    version: "1.1.0",
    downloadUrl: signed.browser_download_url,
    notesUrl: `${releasesUrl}/tag/v1.1.0`,
    size: 36_000_000,
    checksumUrl: checksum.browser_download_url,
  });
});

test("prefers the CI-signed artifact when both signed variants exist", () => {
  const release = selectDownload([{
    tag_name: "v1.0.0",
    assets: [
      diskImage("1.0.0", "locally-signed"),
      diskImage("1.0.0", "signed"),
      asset("1.0.0", "SHA256SUMS"),
    ],
  }]);

  assert.match(release.downloadUrl, /arm64-signed\.dmg$/);
  assert.match(release.checksumUrl, /\/SHA256SUMS$/);
});

test("excludes prereleases and untrusted or incomplete uploads", () => {
  assert.equal(selectDownload([
    { tag_name: "v1.3.0-beta.1", prerelease: true, assets: [diskImage("1.3.0-beta.1", "signed")] },
    { tag_name: "v1.0.2", assets: [diskImage("1.0.2", "signed", { browser_download_url: "https://example.com/vela.dmg" })] },
    { tag_name: "v1.0.1", assets: [diskImage("1.0.1", "locally-signed", { state: "starter" })] },
    { tag_name: "v1.0.0", assets: [diskImage("1.0.0", "signed", { size: 0 })] },
  ]), null);
});

test("orders stable triplets numerically across backports and partial uploads", () => {
  const published = version => ({ tag_name: "v" + version, assets: [diskImage(version, "signed")] });
  const list = [published("1.0.9"), published("1.0.10"), published("0.99.999"), published("1.0.2"),
    { tag_name: "v2.0.0", assets: [diskImage("2.0.0", "signed", { state: "starter" })] }];
  assert.equal(selectDownload(list).version, "1.0.10");
  assert.equal(selectDownload(list.reverse()).version, "1.0.10");
  const fallback = selectDownload([published("1.1.0")]);
  assert.equal(selectDownload(list, fallback), fallback);
  assert.equal(selectDownload([...list, published("1.2.3")], fallback).version, "1.2.3");
  assert.equal(selectDownload([{tag_name: "v1.1.0", assets: [diskImage("1.1.0", "locally-signed")]}], fallback), fallback);
  assert.equal(selectDownload([null, {}, {tag_name: "v4.0.0", assets: [null]}, published("01.2.3")]), null);
  assert.equal(selectDownload(null, fallback), fallback);
});
