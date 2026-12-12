export const repository = "https://github.com/aiomni/vela";
export const releasesUrl = `${repository}/releases`;
export const releasesApi = "https://api.github.com/repos/aiomni/vela/releases?per_page=12";

function compareVersions(left, right) {
  const a = left.split(".").map(BigInt);
  const b = right.split(".").map(BigInt);
  for (let i = 0; i < 3; i++) {
    if (a[i] !== b[i]) return a[i] > b[i] ? 1 : -1;
  }
  return 0;
}

export function selectDownload(releases, fallback = null) {
  let best = fallback;
  if (!Array.isArray(releases)) return best;
  for (const release of releases) {
    if (!Array.isArray(release?.assets) || typeof release.tag_name !== "string") continue;
    const tag = release.tag_name;
    if (release.draft || release.prerelease || !/^v(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}$/.test(tag)) continue;

    const version = tag.slice(1);
    const order = best ? compareVersions(version, best.version) : 1;
    if (order < 0) continue;
    const prefix = `Vela-${version}-macOS-arm64`;
    const base = `${releasesUrl}/download/${tag}`;
    const findAsset = (name) => release.assets.find((asset) =>
      asset?.name === name && asset.state === "uploaded" &&
      Number.isSafeInteger(asset.size) && asset.size > 0 && asset.browser_download_url === `${base}/${name}`
    );

    for (const [suffix, checksumName] of [
      ["signed", "SHA256SUMS"],
      ["locally-signed", "SHA256SUMS-locally-signed"],
    ]) {
      const diskImage = findAsset(`${prefix}-${suffix}.dmg`);
      if (!diskImage) continue;

      // Never replace the packaged CI-signed image with a local build of the same version.
      if (order === 0 && suffix === "locally-signed" && !best.downloadUrl.endsWith("-locally-signed.dmg")) break;
      best = {
        version,
        downloadUrl: diskImage.browser_download_url,
        notesUrl: `${releasesUrl}/tag/${tag}`,
        size: diskImage.size,
        checksumUrl: findAsset(checksumName)?.browser_download_url,
      };
      break;
    }
  }

  return best;
}
