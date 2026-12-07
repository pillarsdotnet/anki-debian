# `anki-debian`

Independent Debian packaging for [`Anki`](https://apps.ankiweb.net/), the
spaced-repetition flashcard program, built from the Linux bundle upstream
publishes.

**`Anki` is not in the Ubuntu archive at all.** `apt-cache policy anki` on a
26.10 host returns no candidate and no versions, and `apt-cache search ^anki`
finds nothing — Debian dropped it before the Rust backend landed and Ubuntu
has not carried it since. Upstream, meanwhile, shipped 11 stable releases in
the twelve months to 2026-12-06, and 19 counting pre-releases. So unlike the
other repacks in this estate, this one replaces nothing: there was no package.

## It repacks upstream's bundle, and that costs 190 MB

Upstream's Linux artifact is a [Briefcase](https://briefcase.readthedocs.io/)
bundle carrying its own `CPython` 3.13 and its own Qt 6 — 8,956 files, about
650 MB installed, 192 MB as a `.deb`. `Anki` is Rust, Python, TypeScript and
Svelte behind PyQt6, so building from source would mean a Rust toolchain,
`ninja`, `node`, `yarn` and the protobuf codegen, and then pinning PyQt6 to
the exact version upstream tests against, to arrive at what upstream already
publishes and supports.

The honest cost is that the bundle duplicates an interpreter and a whole Qt
installation, and **a Qt security update in Ubuntu does not reach it**.
Upstream's bundle is the only Linux build upstream supports, so the
alternative isn't a smaller package — it's no package.

## It depends on six libraries upstream's own installer forgets

`install.sh` carries a `DEBIAN_DEPS` array of 22 packages. In a clean
`ubuntu:26.10` container with exactly that list installed, `ldd` over the Qt
platform plugin, `WebEngineCore`, `Gui`, `Widgets`, `Network` and the launcher
stub still reported six shared-library names (`SONAME`) as `not found`:

| `soname`              | package            | why it matters                                             |
| --------------------- | ------------------ | ---------------------------------------------------------- |
| `libxcb-cursor.so.0`  | `libxcb-cursor0`   | Qt 6.5+ won't start the `xcb` plugin without it            |
| `libxkbfile.so.1`     | `libxkbfile1`      | named in upstream's `docs/linux.md`, never in `install.sh` |
| `libEGL.so.1`         | `libegl1`          |                                                            |
| `libasound.so.2`      | `libasound2t64`    |                                                            |
| `libgssapi_krb5.so.2` | `libgssapi-krb5-2` |                                                            |
| `libXdamage.so.1`     | `libxdamage1`      |                                                            |

Without them the bundle installs and then fails at startup, which is the one
failure a package has no business shipping. `debian/tests/dependencies-are-complete`
re-derives this on the installed package, so the next release cannot quietly
reintroduce the gap.

## Verification: GitHub's digest, then an in-tree pin

Upstream publishes **no signature and no checksum file** — the 26.09.5 release
carries six assets and not one `.asc` or `.sha256`. What it does have is the
releases API's `digest` field, a sha256 computed when the publisher uploaded
the asset and served from `api.github.com` rather than from the CDN the bytes
come from, so a corrupted or substituted download has to match a digest from a
different host to pass.

`debian/orig-source.sh` checks that first, then a sum pinned in
`debian/upstream/checksums`. The pin is kept because the API digest moves if a
release is deleted and re-uploaded, so a release tagged again fails rather than
passing quietly. Neither is a signature, and ranked against the rest of the
estate:

| package               | verifies                                         |
| --------------------- | ------------------------------------------------ |
| `forgejo-runner`      | upstream's OpenPGP signature, key pinned in-tree |
| `ruff`, `uv`, `yq-go` | upstream's published checksum                    |
| **`anki`**            | **the forge's API digest, plus an in-tree pin**  |
| `viu`, `jujutsu`      | a checksum observed on first fetch               |

The sums accumulate rather than being overwritten, so the file becomes a
record of every bundle this repository has packaged.

## What it does differently from `install.sh`

Upstream's installer copies the tree to `/usr/local/share/anki` and then calls
`xdg-mime` against the running user's session. This package:

- installs to **`/usr/lib/anki`**, because the tree is three-quarters ELF and
  `/usr/share` is for architecture-independent files;
- symlinks `/usr/bin/anki` at the launcher rather than wrapping it — the stub
  resolves its siblings through `/proc/self/exe` and an `$ORIGIN` `rpath`, so it
  relocates, verified by running a copied tree through a symlink from an
  unrelated prefix;
- drops the MIME definitions in `/usr/share/mime/packages` and lets **the `dpkg`
  trigger** rebuild the database, so nothing is written into a user's session
  and removal undoes itself;
- ships neither `install.sh` nor `uninstall.sh`, since `dpkg` owns both jobs,
  and not upstream's `README.md` either, which tells the reader to run
  `install.sh`.

`debian/rules` turns off `dh_shlibdeps`, `dh_strip`, `dh_dwz` and
`dh_strip_nondeterminism`, and excludes the bundle from `dh_fixperms`. Each
has a comment saying why; the short version is that none of them should touch
a tree upstream built, and `dh_shlibdeps` in particular resolved shared-library names for
PostgreSQL, MySQL, Oracle, Firebird, ODBC, CUPS, GTK 3 and `speech-dispatcher`
from optional Qt plugins `Anki` never loads.

## `amd64` only

Upstream also publishes `linux-aarch64`. Adding it means a second fetch in
`debian/orig-source.sh` and an `Architecture:` line; nothing in this estate
needs it yet.

## Updating to a new release

```sh
dch -v <version>-1          # or: uscan --report, to see what is out
debian/orig-source.sh <version>
tar -xzf ../anki_<version>.orig.tar.gz
dpkg-buildpackage -us -uc -b
```

The build asserts that the bundle's own `dist-info` agrees with
`debian/changelog`, for both `anki` and `aqt`, so a stale orig tarball fails
rather than building happily under a new version number. Note that upstream
normalises the version inside the bundle — the release tagged `26.09.5`
contains `anki-26.9.5.dist-info` — and `debian/rules` strips the leading zeros
itself.

Then `autopkgtest` the result before publishing it:

```sh
autopkgtest ../anki_<version>-1_amd64.deb -- null
```
