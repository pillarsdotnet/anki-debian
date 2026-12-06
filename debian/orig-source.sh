#!/bin/bash
# Fetch the upstream Linux bundle, verify it twice, and assemble the orig
# tarball dpkg-buildpackage expects.
#
# UPSTREAM PUBLISHES NO SIGNATURE AND NO CHECKSUM FILE. The GitHub release for
# 26.09.5 carries six assets - two Linux bundles, two macOS images, two
# Windows installers - and not one .asc or .sha256 beside any of them, checked
# 2026-12-06. So the forgejo-runner package's approach next door, pinning
# upstream's OpenPGP key and refusing anything it did not sign, is not
# available here.
#
# WHAT IS AVAILABLE IS GITHUB'S OWN DIGEST, and it is better than the
# first-fetch pinning this script was first written to use. The releases API
# reports a "digest" field per asset - "sha256:fc8a5bfd..." for this one -
# computed by GitHub when the publisher uploaded it. Two things make it worth
# checking:
#
#   * It comes from api.github.com over a separate TLS connection, while the
#     bytes come from the release CDN. A corrupted, truncated or substituted
#     download has to match a digest served by a different host to pass.
#   * It is an attestation about what the publisher uploaded, rather than a
#     record of what this script happened to receive the first time.
#
# It is still NOT a signature: it says nothing about whether Ankitects
# intended those bytes, only that GitHub received them, and a GitHub
# compromise defeats it. Ranking the repacks in this estate honestly:
#
#   forgejo-runner  upstream's OpenPGP signature, key pinned in-tree
#   ruff, uv, yq-go upstream's published checksum
#   anki            the forge's API digest, plus an in-tree pin
#   viu, jujutsu    a checksum observed on first fetch
#
# THE IN-TREE PIN IS KEPT AS WELL, and checked second. The API digest moves if
# a release is deleted and re-uploaded; the committed sum does not, so a
# retagged release fails here rather than passing quietly. The two together
# cover different failures, which is why both run.
#
# THE SUMS ACCUMULATE, one line per asset, rather than being overwritten each
# release as viu's are. Upstream ships roughly monthly - 11 stable releases in
# the twelve months to 2026-12-06 - and the asset name carries the version, so
# the
# file becomes a record of every bundle this repository has packaged, and a
# re-fetch of an older version is still checked. "--ignore-missing" is what
# lets one file describe many versions.
#
# THE TOP-LEVEL DIRECTORY IS RENAMED to "bundle". Upstream's tarball unpacks
# to "anki-26.9.5-linux-x86_64.tar" - a directory whose name ends in ".tar",
# carrying a PEP 440 normalised version that differs from the tag (26.9.5
# against 26.09.5). Carrying either quirk into the orig would force
# debian/rules to interpolate a second spelling of the version into every path
# it touches. The version is already in the tarball's name and in
# debian/changelog.
#
# Usage: debian/orig-source.sh <upstream-version>   e.g. "26.09.5"
set -euo pipefail

version="${1:?usage: $0 <upstream-version>}"
here="$(cd "$(dirname "$0")" && pwd)"
sums="$here/upstream/checksums"

asset="anki-${version}-linux-x86_64.tar.zst"
repo="ankitects/anki"
base="https://github.com/${repo}/releases/download/${version}"
api="https://api.github.com/repos/${repo}/releases/tags/${version}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

echo "asking api.github.com for the published digest" >&2
curl -fsSL --max-time 120 -H 'Accept: application/vnd.github+json' -o release.json "$api"
want="$(python3 -I - "$asset" <<'PY'
import json, sys
name = sys.argv[1]
with open("release.json", encoding="utf-8") as fh:
    rel = json.load(fh)
for a in rel.get("assets", []):
    if a.get("name") == name:
        digest = a.get("digest") or ""
        if not digest.startswith("sha256:"):
            sys.exit(f"asset {name} has no sha256 digest: {digest!r}")
        print(digest.split(":", 1)[1])
        break
else:
    sys.exit(f"release has no asset named {name}")
PY
)"
echo "  GitHub reports sha256:$want" >&2

echo "fetching $asset" >&2
curl -fsSL --max-time 900 -o "$asset" "${base}/${asset}"

echo "checking the download against GitHub's digest" >&2
printf '%s  %s\n' "$want" "$asset" > api-digest.sha256
if ! sha256sum --check --strict api-digest.sha256; then
    echo "REFUSING: $asset does not match the digest the API published." >&2
    exit 1
fi

if grep -qF "  $asset" "$sums" 2>/dev/null; then
    echo "checking $asset against the in-tree pin" >&2
    sha256sum --check --strict --ignore-missing "$sums"
else
    echo "no in-tree pin for $asset yet - recording the verified sum" >&2
    sha256sum "$asset" | tee -a "$sums" >&2
fi

# Upstream's directory name is unpredictable enough to be worth discovering
# rather than reconstructing: it embeds a normalised version and ends in
# ".tar". Take whatever single directory the tarball unpacks to.
tar --zstd -xf "$asset"
rm -f "$asset"
mapfile -t roots < <(find . -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
if [ "${#roots[@]}" -ne 1 ]; then
    echo "REFUSING: expected one top-level directory in $asset, got ${#roots[@]}" >&2
    printf '  %s\n' "${roots[@]}" >&2
    exit 1
fi
mv -- "${roots[0]}" bundle

# The sum the BUILD checks, after dpkg-source has unpacked the orig and the
# tarball itself is long gone. The launcher stub stands in for the tree: it is
# the one file certain to change between releases, and a per-file manifest of
# 8,956 entries would be committed noise.
( cd bundle && sha256sum anki ) \
    | sed 's|anki$|bundle/anki|' > "$here/upstream/stub-sha256"

# gzip, not xz. The payload is already-compressed Qt and CPython, so xz -6
# spends minutes to save a few per cent; dpkg-source accepts bzip2, gzip,
# lzma and xz, and not the zstd upstream ships.
#
# NO --mtime, UNLIKE THE OTHER REPACKS HERE. Forcing "@0" is the usual way to
# make a repack reproducible, and on the first build of this package it made
# lintian emit 7,855 package-contains-ancient-file errors - one per file dated
# 1970-01-01. Upstream's bundle already carries a single uniform timestamp
# across every file, so sorting the member order and normalising ownership is
# enough for the same input to produce the same tarball, and upstream's own
# dates survive into the package.
tar --sort=name --owner=root:0 --group=root:0 \
    -czf "$here/../../anki_${version}.orig.tar.gz" bundle
echo "wrote ../anki_${version}.orig.tar.gz" >&2
