#!/usr/bin/env python3
"""Make the rpv1 dist tree carry the repository MITNC-1.1 license.

Usage:
    python postprocess-dist.py [repo_root] [version] [dist_dir] [zip_out_dir] [--no-package]

repo_root defaults to two levels above this script (the repository root).
version defaults to 1.0.0 and should match build-dist.ps1's -Version value.
dist_dir is the generated deployment tree (default <repo>/dist/build/rpv1,
the unified build staging tree). zip_out_dir is where the final package is
written (default <repo>/dist/release).
--no-package finalizes the deployment tree only: header, README and MANIFEST
are written, and the release zip is not created or updated.

The script is idempotent and only uses the Python standard library:

  1. copy <repo>/LICENSE -> <dist_dir>/LICENSE
  2. prepend the 4-line pure "--" MITNC-1.1 header to rpv.lua, rpv-bundle.lua,
     install.lua and core_switch/rpv.lua inside <dist_dir>/ unless the file
     already starts with it;
     an existing legacy MIT header is upgraded in place
  3. rewrite the deployment README.md license paragraph and file list,
     upgrading the legacy MIT wording or the older no-license wording
  4. regenerate <dist_dir>/MANIFEST.txt: sha256 / crc32 / size / path for every
     shipped file (includes LICENSE, excludes MANIFEST.txt and the zip)
  5. write <dist_dir>/../release/rpv1-v<version>.zip (or zip_out_dir) as ONE
     package whose root IS the
     production deployment layout: rpv.lua, rpv/, compat/, examples/, the
     installer, bundle, docs, LICENSE and MANIFEST.txt sit directly at the zip
     root, so unzipping at a computer root gives /rpv.lua and /rpv/. There is
     no wrapper directory.

All generated text here is ASCII; the copied LICENSE is kept verbatim.
"""
import hashlib
import sys
import zipfile
import zlib
from pathlib import Path

HEADER = (
    b"-- SPDX-License-Identifier: LicenseRef-MITNC-1.1\n"
    b"-- Copyright (c) 2026 ymd1010cat - RPV1 (Rednet Protocol Version 1)\n"
    b"-- MITNC-1.1 (MIT + No Capture License); full text in the repository LICENSE file:\n"
    b"-- https://github.com/ymd1010cat/CC-Tweaked-Program-Storage/blob/main/LICENSE\n"
)

LEGACY_HEADER = (
    b"-- SPDX-License-Identifier: MIT\n"
    b"-- Copyright (c) 2026 ymd1010cat - RPV1 (Rednet Protocol Version 1)\n"
    b"-- MIT License; full text in the repository LICENSE file:\n"
    b"-- https://github.com/ymd1010cat/CC-Tweaked-Program-Storage/blob/main/LICENSE\n"
)

HEADERED = ("rpv.lua", "rpv-bundle.lua", "install.lua", "core_switch/rpv.lua")

OLD_PARA = (
    "This package is an internal deployment artifact: no license is granted and it is\n"
    "not published outside the project.\n"
)
LEGACY_MIT_PARA = (
    "This package is distributed under the MIT License: see ``LICENSE`` in this\n"
    "release and the repository's LICENSE file.\n"
)
NEW_PARA = (
    "This package is distributed under the MITNC-1.1 (MIT + No Capture) License:\n"
    "see ``LICENSE`` in this release and the repository's LICENSE file.\n"
)

OLD_LIST = "    MANIFEST.txt                 sha256 / crc32 / size for every file\n"
LEGACY_LICENSE_LIST = "    LICENSE                      MIT license text\n"
LICENSE_LIST = "    LICENSE                      MITNC-1.1 license text\n"

# fixed zip timestamp so repeated builds produce byte-identical archives
ZIP_DATE = (1980, 1, 1, 0, 0, 0)


def crc32(data: bytes) -> int:
    return zlib.crc32(data) & 0xFFFFFFFF


def dist_files(dist: Path, *, skip_manifest: bool, skip_zip: bool) -> list:
    files = []
    for p in dist.rglob("*"):
        if not p.is_file():
            continue
        if skip_manifest and p.name == "MANIFEST.txt":
            continue
        if skip_zip and p.suffix.lower() == ".zip":
            continue
        files.append(p)
    files.sort(key=lambda p: p.relative_to(dist).as_posix().lower())
    return files


def main(argv: list) -> int:
    here = Path(__file__).resolve()
    args = list(argv)
    no_package = "--no-package" in args
    if no_package:
        args.remove("--no-package")
    repo = Path(args[1]).resolve() if len(args) > 1 else here.parent.parent.parent
    version = args[2] if len(args) > 2 else "1.0.0"
    if not version or "/" in version or "\\" in version:
        raise SystemExit(f"invalid version: {version!r}")

    dist = Path(args[3]).resolve() if len(args) > 3 else repo / "dist" / "build" / "rpv1"
    zip_out = Path(args[4]).resolve() if len(args) > 4 else repo / "dist" / "release"
    license_src = repo / "LICENSE"
    if not dist.is_dir():
        raise SystemExit(f"missing dist directory: {dist}")
    if not license_src.is_file():
        raise SystemExit(f"missing license file: {license_src}")
    if not no_package:
        zip_out.mkdir(parents=True, exist_ok=True)

    # 1. LICENSE ---------------------------------------------------------------
    (dist / "LICENSE").write_bytes(license_src.read_bytes())

    # 2. MITNC-1.1 header ------------------------------------------------------
    header_added = []
    for name in HEADERED:
        p = dist / name
        if not p.is_file():
            raise SystemExit(f"missing build output: {p}")
        data = p.read_bytes()
        if data.startswith(HEADER):
            continue
        if data.startswith(LEGACY_HEADER):
            data = data[len(LEGACY_HEADER):]
        p.write_bytes(HEADER + data)
        header_added.append(name)

    # 3. deployment README -----------------------------------------------------
    readme = dist / "README.md"
    if not readme.is_file():
        raise SystemExit(f"missing build output: {readme}")
    text = readme.read_bytes().decode("utf-8")
    readme_changed = False
    if OLD_PARA in text:
        text = text.replace(OLD_PARA, NEW_PARA, 1)
        readme_changed = True
    elif LEGACY_MIT_PARA in text:
        text = text.replace(LEGACY_MIT_PARA, NEW_PARA, 1)
        readme_changed = True
    elif NEW_PARA not in text:
        raise SystemExit(
            "README.md: no recognized license paragraph was found; update the "
            "OLD_PARA/LEGACY_MIT_PARA/NEW_PARA anchors in postprocess-dist.py"
        )
    if LICENSE_LIST not in text:
        if LEGACY_LICENSE_LIST in text:
            text = text.replace(LEGACY_LICENSE_LIST, LICENSE_LIST, 1)
            readme_changed = True
        elif OLD_LIST in text:
            text = text.replace(OLD_LIST, OLD_LIST + LICENSE_LIST, 1)
            readme_changed = True
        else:
            raise SystemExit(
                "README.md: no recognized LICENSE file-list entry was found; "
                "update the file-list anchors in postprocess-dist.py"
            )
    if readme_changed:
        readme.write_bytes(text.encode("utf-8"))

    # 4. MANIFEST.txt ----------------------------------------------------------
    manifest_files = dist_files(dist, skip_manifest=True, skip_zip=True)
    lines = [
        f"# RPV1 library {version} - sha256 / crc32 / size / path",
        "# generated by poc/build-dist.ps1 (do not edit)",
    ]
    for p in manifest_files:
        data = p.read_bytes()
        rel = p.relative_to(dist).as_posix()
        lines.append(f"{hashlib.sha256(data).hexdigest()} {crc32(data):08x} {len(data)} {rel}")
    (dist / "MANIFEST.txt").write_bytes(("\n".join(lines) + "\n").encode("ascii"))

    # 5. zip (skipped entirely with --no-package: deployment tree only) --------
    zip_files = dist_files(dist, skip_manifest=False, skip_zip=True)
    if not no_package:
        zip_path = zip_out / f"rpv1-v{version}.zip"
        with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            for p in zip_files:
                arc = p.relative_to(dist).as_posix()
                info = zipfile.ZipInfo(arc, date_time=ZIP_DATE)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                zf.writestr(info, p.read_bytes(), compresslevel=9)

    print(
        "postprocessed "
        f"repo={repo} version={version} "
        f"header_added={','.join(header_added) if header_added else '-'} "
        f"readme_updated={'yes' if readme_changed else 'no'} "
        f"manifest_files={len(manifest_files)} zip_files={len(zip_files)} "
        f"packaged={'no' if no_package else 'yes'}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
