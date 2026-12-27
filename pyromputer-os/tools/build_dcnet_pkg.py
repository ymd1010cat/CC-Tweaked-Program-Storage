#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Build the Pyromputer OS dcnet package into the unified build tree.

    python tools/build_dcnet_pkg.py [--out DIR]

Default output (git-ignored, shared by every build):

    <repo>/dist/build/dcnet/psh-pkg/       the complete package tree
    <repo>/dist/build/dcnet/dist/          single-file programs (input)

The hand-written skeleton stays in pyromputer-os/tools/pkgs/dcnet/ (manifest,
README, bin/dcnet.lua, etc/dcnet.conf.example); generated files never go back
into the source tree.  The build starts from dcnet/tools/build.py (into the
staging dist/ above) and then assembles:

    dcnet/src/lib/*.lua     ->  <out>/lib/dcnet/*.lua
    dcnet/src/jobs/*.lua    ->  <out>/jobs/*.lua
    <staging>/worker.lua    ->  <out>/share/worker.lua
"""

import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
DCNET = REPO / "dcnet"
SKELETON = HERE / "pkgs" / "dcnet"
BUILD = REPO / "dist" / "build" / "dcnet"
DIST_OUT = BUILD / "dist"
OUT = BUILD / "psh-pkg"

SKELETON_FILES = ("manifest", "README", "bin/dcnet.lua", "etc/dcnet.conf.example")


def read(path):
    return path.read_text(encoding="utf-8")


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8", newline="\n")


def rebuild_dist(out_dir):
    script = DCNET / "tools" / "build.py"
    if not script.exists():
        sys.exit("dcnet/tools/build.py not found: %s" % DCNET)
    subprocess.run([sys.executable, str(script), "--out", str(out_dir)],
                   cwd=str(DCNET), check=True)


def copy_tree(src, dst, suffix=".lua"):
    if dst.exists():
        shutil.rmtree(dst)
    dst.mkdir(parents=True, exist_ok=True)
    n = 0
    for path in sorted(src.iterdir()):
        if path.is_file() and path.suffix == suffix:
            write(dst / path.name, read(path))
            n += 1
    return n


def main(argv=None):
    parser = argparse.ArgumentParser(description="build the psh dcnet package in dist/build/dcnet/psh-pkg")
    parser.add_argument("--out", default=str(OUT), help="package output directory (default: <repo>/dist/build/dcnet/psh-pkg)")
    args = parser.parse_args(argv)
    out = Path(args.out).resolve()
    if out == SKELETON.resolve() or SKELETON.resolve() in out.parents:
        sys.exit("refusing to write generated package files into the source skeleton: %s" % SKELETON)
    if not (DCNET / "src" / "lib").is_dir():
        sys.exit("dcnet source tree not found: %s" % DCNET)
    for rel in SKELETON_FILES:
        if not (SKELETON / rel).is_file():
            sys.exit("missing hand-written package source: %s" % (SKELETON / rel))

    rebuild_dist(DIST_OUT)

    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True, exist_ok=True)
    for rel in SKELETON_FILES:
        dst = out / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(SKELETON / rel, dst)

    libs = copy_tree(DCNET / "src" / "lib", out / "lib" / "dcnet")
    jobs = copy_tree(DCNET / "src" / "jobs", out / "jobs")

    worker = DIST_OUT / "worker.lua"
    if not worker.exists():
        sys.exit("missing %s (run dcnet/tools/build.py)" % worker)
    write(out / "share" / "worker.lua", read(worker))

    print("dcnet package: %d modules, %d jobs, worker %d bytes"
          % (libs, jobs, (out / "share" / "worker.lua").stat().st_size))
    print("output: %s" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
