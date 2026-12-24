#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Build the dcnet release assets.

    python tools/release_dcnet.py

Output (git-ignored):

    dist/release-dcnet/
        dcnet-1.3.2.zip                 standalone project (dcnet/ + LICENSE)
        dcnet-psh-package-1.3.2.zip     Pyromputer OS package contents + LICENSE
        dcnet-worker-1.3.2.zip          compute-node image + LICENSE
        psh-cjk-font.zip                Minecraft resource pack for "lang zh"
        dcnet-INSTALL.txt
        SHA256SUMS.txt
        RELEASE.md                      GitHub release body for this commit

The body is dcnet/docs/RELEASE-dcnet.md with {{COMMIT}} replaced by HEAD.
"""

import hashlib
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
PSH = HERE.parent
REPO = PSH.parent
DCNET = REPO / "dcnet"
PKG = HERE / "pkgs" / "dcnet"
WORKER = PSH / "dist" / "worker-image"
OUT = PSH / "dist" / "release-dcnet"
RESPACK = PSH / "tools" / "respack" / "make_pack.py"
FONT_PACK = "psh-cjk-font.zip"

VERSION = "1.3.2"
SKIP_DIRS = {".git", "__pycache__", ".ccdata", ".cloud_url", ".pytest_cache"}
SKIP_SUFFIX = {".pyc", ".pyo"}


def run(*cmd):
    subprocess.run([sys.executable, *cmd], cwd=str(PSH), check=True)


def skip(path: Path):
    if any(part in SKIP_DIRS for part in path.parts):
        return True
    return path.suffix in SKIP_SUFFIX


def add_tree(zf, src: Path, prefix: str, skip_root=None):
    for path in sorted(src.rglob("*")):
        if not path.is_file():
            continue
        if skip(path):
            continue
        if skip_root and path == skip_root:
            continue
        rel = path.relative_to(src).as_posix()
        zf.write(path, (prefix + "/" + rel) if prefix else rel)


def add_license(zf):
    zf.write(REPO / "LICENSE", "LICENSE")


def sha256(path: Path):
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def build_zip(name, fill):
    path = OUT / name
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
        fill(zf)
        add_license(zf)
    return path


def install_text(project, package, worker, font_pack):
    return """dcnet %s - installation
====================================

A. Standalone (no Pyromputer OS)
   - master: copy dist/master.lua from the project zip to the master computer.
   - worker: copy dist/worker.lua to every worker computer.
   - screen (optional): copy dist/screen.lua to a computer with a monitor to show
     the master panel there; it registers itself, no master-side config needed.
   - wire all computers to the same wired network (wired modem + cable), then
     run the programs. Workers need no job files; the master sends job code
     with each task.

B. Pyromputer OS package (master / machine with the full shell)
   - unzip dcnet-psh-package-%s.zip into <store>/usr/pkgs/dcnet/
     (or publish it from the pkgserver repository and run "pkg install dcnet").
   - /etc/dcnet.conf:
         root=/var/lib/dcnet
         boot=master
         multishell=1
         forward=1
         #transport=rednet
         #key=...
   - reboot: tab 1 is dcnet master, tab 2 is psh. Lines typed in psh are queued
     to the master; use "dcnet log" to read its output.
   - "dcnet screen" on a computer with a monitor shows the master panel there.

C. Compute-node image
   - unzip dcnet-worker-%s.zip into the computer's filesystem root, so that
     startup.lua lands at /startup.lua.
   - boot: it runs "dcnet worker --headless" in a loop. No psh, no fonts, no UI.
   - its log is /var/lib/dcnet/logs/node-<id>.log.

D. Minecraft client resource pack (only needed for "lang zh")
   - put %s into <minecraft>/resourcepacks/ and enable it in Options >
     Resource Packs. It is a client-side pack: do NOT copy it into any
     in-game computer.
   - the in-game glyph disks are a different, in-game artifact:
     pyromputer-os-fonts-size12-two-disks.zip from the Pyromputer OS release.
     Without the disks "lang zh" stays English (it never renders garbage).
   - rebuild it for another Minecraft version with
     python tools/respack/make_pack.py --out psh-cjk-font.zip --pack-format N

Assets
------
%s  %d bytes
%s  %d bytes
%s  %d bytes
%s  %d bytes

License: MITNC-1.0 (LICENSE in each zip).
""" % (VERSION, VERSION, VERSION, FONT_PACK,
       project.name, project.stat().st_size,
       package.name, package.stat().st_size,
       worker.name, worker.stat().st_size,
       font_pack.name, font_pack.stat().st_size)


def main():
    run(str(HERE / "build_dcnet_pkg.py"))
    run(str(HERE / "build_worker.py"))

    if OUT.exists():
        for child in OUT.iterdir():
            if child.is_file():
                child.unlink()
    OUT.mkdir(parents=True, exist_ok=True)

    project = build_zip("dcnet-%s.zip" % VERSION,
                        lambda zf: add_tree(zf, DCNET, "dcnet"))
    package = build_zip("dcnet-psh-package-%s.zip" % VERSION,
                        lambda zf: add_tree(zf, PKG, ""))
    worker = build_zip("dcnet-worker-%s.zip" % VERSION,
                       lambda zf: add_tree(zf, WORKER, ""))

    # the CJK resource pack is a Minecraft client asset, not an in-game file:
    # it is built here so "download psh-cjk-font.zip from the dcnet release"
    # in dcnet/README.md stays true. make_pack.py writes fixed timestamps, so
    # this stays byte-reproducible like the other three assets.
    run(str(RESPACK), "--out", str(OUT / FONT_PACK), "--quiet")
    font_pack = OUT / FONT_PACK
    if not font_pack.is_file():
        raise SystemExit("release: %s was not produced" % FONT_PACK)

    (OUT / "dcnet-INSTALL.txt").write_text(
        install_text(project, package, worker, font_pack), encoding="utf-8", newline="\n")

    sums = []
    for path in (project, package, worker, font_pack):
        sums.append("%s  %s" % (sha256(path), path.name))
    (OUT / "SHA256SUMS.txt").write_text("\n".join(sums) + "\n",
                                       encoding="utf-8", newline="\n")

    body = (DCNET / "docs" / "RELEASE-dcnet.md").read_text(encoding="utf-8")
    commit = subprocess.check_output(
        ["git", "rev-parse", "HEAD"], cwd=str(REPO), text=True).strip()
    (OUT / "RELEASE.md").write_text(body.replace("{{COMMIT}}", commit),
                                    encoding="utf-8", newline="\n")

    total = sum(p.stat().st_size for p in OUT.iterdir() if p.is_file())
    print("release: %d files, %d bytes" % (
        sum(1 for p in OUT.iterdir() if p.is_file()), total))
    for p in sorted(OUT.iterdir()):
        print("  %-34s %9d" % (p.name, p.stat().st_size))


if __name__ == "__main__":
    main()
