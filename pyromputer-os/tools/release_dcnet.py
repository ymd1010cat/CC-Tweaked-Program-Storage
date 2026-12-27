#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Build the dcnet release as ONE deployment package.

    python pyromputer-os/tools/release_dcnet.py --out dist/release
    python pyromputer-os/tools/release_dcnet.py --no-package [--deploy-dir DIR]

Build rule: one project, one package.  Output is
<repository>/dist/release/dcnet-v<version>.zip.  The directories inside it are
the production deployment layouts:

    dccomp/                    standalone deployment directory: copy this folder
                               to a computer root, giving /dccomp/master.lua,
                               /dccomp/worker.lua, /dccomp/screen.lua,
                               /dccomp/bootstrap.lua, /dccomp/install.lua and
                               /dccomp/jobs/*.lua
    psh-package/usr/pkgs/dcnet/  the Pyromputer OS package store path; copy
                               this directory into <store>/usr/pkgs/dcnet/
    compute-node/              the compute-node computer's filesystem root:
                               startup.lua, usr/pkgs/dcnet/, README
    cloud-server/server.py     optional Python reference cloud server (host)

The zip is written deterministically by tools/release_pack.py.  The GitHub
release body is only produced when --notes-out is given; the release assets
are the one zip.

Intermediate artifacts are rebuilt under the unified, git-ignored tree
<repository>/dist/build/dcnet/ (dist/ single-file programs, psh-pkg/, and
worker-image/); nothing is written into dcnet/ or pyromputer-os/tools/pkgs/.
With --no-package only the finished deployment tree is written (default
<repository>/dist/deploy/dcnet/) and no zip is created or updated.
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
PSH = HERE.parent
REPO = PSH.parent
DCNET = REPO / "dcnet"
BUILD = REPO / "dist" / "build" / "dcnet"
PKG = BUILD / "psh-pkg"
WORKER = BUILD / "worker-image"
DEFAULT_DEPLOY_DIR = REPO / "dist" / "deploy" / "dcnet"
sys.path.insert(0, str(REPO / "tools"))
import release_pack                                             # noqa: E402

SKIP_DIRS = {".git", "__pycache__", ".ccdata", ".cloud_url", ".pytest_cache"}
SKIP_SUFFIX = {".pyc", ".pyo"}


def run(*cmd):
    subprocess.run([sys.executable, *cmd], cwd=str(PSH), check=True)


def skip(path):
    return any(part in SKIP_DIRS for part in path.parts) or path.suffix in SKIP_SUFFIX


def copy_tree(src, dst):
    """Copy a staged tree, dropping host-only bytecode/cache material."""
    count = 0
    for path in sorted(Path(src).rglob("*")):
        if not path.is_file() or skip(path.relative_to(src)):
            continue
        target = Path(dst) / path.relative_to(src)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target)
        count += 1
    return count


def measure(root):
    return sum(p.stat().st_size for p in Path(root).rglob("*") if p.is_file())


def manifest_value(path, key):
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        k, _, value = line.partition("=")
        if k.strip() == key and value.strip():
            return value.strip()
    raise SystemExit("dcnet: %s carries no %s" % (path, key))


def install_text(version, sizes):
    return """dcnet %(v)s - package layout
============================

ONE release package. Each top-level directory below is a production deployment
layout, not a copy of the source repository.

  dccomp/                       %(dccomp)s B
  psh-package/usr/pkgs/dcnet/   %(psh)s B
  compute-node/                 %(node)s B
  cloud-server/                 %(cloud)s B

A. Standalone (no Pyromputer OS)
   Copy the dccomp/ folder to the root of a CraftOS computer so that it lands at
   /dccomp/ (master.lua, worker.lua, screen.lua, bootstrap.lua, install.lua and
   jobs/). Then:
     - master:  shell.run("/dccomp/master.lua")
     - worker:  shell.run("/dccomp/worker.lua") on every worker computer
     - screen (optional): shell.run("/dccomp/screen.lua") on a computer with a
       monitor; it registers itself, no master-side config needed.
   Wire all computers to the same wired network (wired modem + cable).
   /dccomp/install.lua is the one-click installer (same options as before:
   all, master, worker, screen, jobs; --startup=..., --force, --cleanup).
   Workers need no job files; the master sends job code with each task.

B. Pyromputer OS package (master / machine with the full shell)
   The package contents are under psh-package/usr/pkgs/dcnet/ (manifest,
   bin/dcnet.lua, lib/dcnet/, jobs/, share/, etc/, README). Copy that directory
   into a package store's usr/pkgs/dcnet/ (on the computer: /usr/pkgs/dcnet/),
   or unpack psh-package/ at the store root; or publish it from the pkgserver
   repository and run "pkg install dcnet".
   /etc/dcnet.conf:
         root=/var/lib/dcnet
         boot=master
         multishell=1
         forward=1
         #transport=rednet
         #key=...
   Reboot: tab 1 is dcnet master, tab 2 is psh. Lines typed in psh are queued
   to the master; use "dcnet log" to read its output.
   "dcnet screen" on a computer with a monitor shows the master panel there.

C. Compute-node image
   compute-node/ is the node computer's filesystem root: copy its CONTENTS
   (startup.lua, usr/, README) to the computer root, so that startup.lua lands
   at /startup.lua. On boot it runs "dcnet worker --headless" in a loop. No
   psh, no fonts, no UI. Its log is /var/lib/dcnet/logs/node-<id>.log.

D. Cloud server (optional, host side)
   cloud-server/server.py is the Python 3 reference server for offloading work
   to an internet compute service. Run it on a host with Python 3; it is not an
   in-game file. See the project README section on cloud offload.

E. Minecraft client resource pack (only needed for "lang zh")
   The in-game shell's CJK client pack psh-cjk-font.zip now ships inside the
   Pyromputer OS package (resourcepack/psh-cjk-font.zip), together with the
   in-game glyph media (fonts/part1, fonts/part2). It is a Minecraft client
   resource pack: do NOT copy it into any in-game computer.

The package root carries README.md and LICENSE (MITNC-1.1). The files inside
the folders are the deployed files; no tests or development tools are shipped.
""" % {
        "v": version,
        "dccomp": sizes["dccomp"],
        "psh": sizes["psh"],
        "node": sizes["node"],
        "cloud": sizes["cloud"],
    }


def build(out, notes_out=None, no_package=False, deploy_dir=None):
    # Rebuild the single-file programs, the psh package sources and the node
    # image first, so the package always matches the source tree.
    run(str(HERE / "build_dcnet_pkg.py"))
    run(str(HERE / "build_worker.py"))

    version = manifest_value(PKG / "manifest", "version")
    package_name = "dcnet-v%s.zip" % version

    if no_package:
        deploy_dir = Path(deploy_dir or DEFAULT_DEPLOY_DIR).resolve()
        os.makedirs(deploy_dir.parent, exist_ok=True)
        work = tempfile.mkdtemp(prefix=".release-dcnet-", dir=str(deploy_dir.parent))
    else:
        os.makedirs(out, exist_ok=True)
        work = tempfile.mkdtemp(prefix=".release-dcnet-", dir=out)
    try:
        stage = Path(work) / "stage"
        stage.mkdir()

        # A. standalone: /dccomp/
        dccomp = stage / "dccomp"
        dccomp.mkdir()
        for name in ("master.lua", "worker.lua", "screen.lua", "bootstrap.lua", "install.lua"):
            src = BUILD / "dist" / name
            if not src.is_file():
                raise SystemExit("dcnet: missing built file: %s" % src)
            shutil.copyfile(src, dccomp / name)
        for job in sorted((DCNET / "src" / "jobs").glob("*.lua")):
            (dccomp / "jobs").mkdir(exist_ok=True)
            shutil.copyfile(job, dccomp / "jobs" / job.name)

        # B. Pyromputer OS package: the store path itself is inside the zip.
        psh_pkg = stage / "psh-package" / "usr" / "pkgs" / "dcnet"
        if not (PKG / "manifest").is_file():
            raise SystemExit("dcnet: missing psh package: %s" % PKG)
        copy_tree(PKG, psh_pkg)

        # C. compute-node whole-machine image: its folder is the computer root.
        node = stage / "compute-node"
        if not (WORKER / "startup.lua").is_file():
            raise SystemExit("dcnet: worker image was not built: %s" % WORKER)
        copy_tree(WORKER, node)

        # D. optional host-side reference cloud server.
        cloud = stage / "cloud-server"
        cloud.mkdir()
        shutil.copyfile(DCNET / "cloud" / "server.py", cloud / "server.py")

        # Root documents.
        shutil.copyfile(REPO / "LICENSE", stage / "LICENSE")
        shutil.copyfile(DCNET / "README.md", stage / "README.md")
        sizes = {
            "dccomp": measure(dccomp),
            "psh": measure(psh_pkg),
            "node": measure(node),
            "cloud": measure(cloud),
        }
        (stage / "INSTALL.txt").write_text(
            install_text(version, sizes), encoding="ascii", newline="\n")

        if no_package:
            # Deployment mode: keep the finished production-layout tree under
            # dist/deploy/<project>/ and create/update no zip at all.
            if deploy_dir.is_dir():
                shutil.rmtree(deploy_dir)
            elif deploy_dir.exists():
                deploy_dir.unlink()
            shutil.move(str(stage), str(deploy_dir))
            final = deploy_dir
        else:
            tmp_zip = Path(work) / package_name
            release_pack.write_zip(tmp_zip, stage)
            final = Path(out) / package_name
            os.replace(tmp_zip, final)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    if notes_out:
        body = (DCNET / "docs" / "RELEASE-dcnet.md").read_text(encoding="utf-8")
        commit = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=str(REPO), text=True).strip()
        notes = Path(notes_out)
        notes.parent.mkdir(parents=True, exist_ok=True)
        notes.write_text(body.replace("{{COMMIT}}", commit),
                         encoding="utf-8", newline="\n")

    if no_package:
        print("release: deployment tree %s (no package written)" % final)
        print("  dccomp %d B, psh-package %d B, compute-node %d B, cloud-server %d B"
              % (sizes["dccomp"], sizes["psh"], sizes["node"], sizes["cloud"]))
        return final

    with zipfile.ZipFile(final) as zf:
        members = zf.namelist()
    print("release: %s  %d B  sha256=%s  files=%d"
          % (final, final.stat().st_size, release_pack.sha256_file(final), len(members)))
    print("  dccomp %d B, psh-package %d B, compute-node %d B, cloud-server %d B"
          % (sizes["dccomp"], sizes["psh"], sizes["node"], sizes["cloud"]))
    return final


def main(argv=None):
    parser = argparse.ArgumentParser(description="build the dcnet release as one package")
    parser.add_argument("--out", default=str(REPO / "dist" / "release"),
                        help="directory to write dcnet-v<version>.zip in (default: <repo>/dist/release)")
    parser.add_argument("--notes-out", default=None,
                        help="optional path for the GitHub release body (RELEASE-dcnet.md with commit)")
    parser.add_argument("--no-package", action="store_true",
                        help="write only the deployment tree (default dist/deploy/dcnet), no zip")
    parser.add_argument("--deploy-dir", default=str(DEFAULT_DEPLOY_DIR),
                        help="deployment tree directory used with --no-package")
    args = parser.parse_args(argv)
    build(args.out, args.notes_out, no_package=args.no_package, deploy_dir=args.deploy_dir)
    return 0


if __name__ == "__main__":
    sys.exit(main())
