#!/usr/bin/env python3
"""Build one release package per project, laid out as production deploys it.

Build rule: ONE PROJECT, ONE PACKAGE.  Every project in this driver produces a
single zip in --out.  The directories inside that zip are not the repository
tree: they are the deployment layout.  Each directory is one machine, one
medium or one ready-to-install package, and the relative paths below it are the
paths the files occupy on the real machine.  Copying a folder's contents to its
target root is the deployment step.

This is the ONE entry point for the release set. Every project is delegated to
its own builder, but all of them follow the same rule and write into the same
unified, git-ignored artifact tree at the repository root:

    dist/release/<project>[-v<version>].zip   final packages (one per project)
    dist/build/<project>/                     intermediate build tree
    dist/SHA256SUMS.txt                       unified checksum index of dist/release
    dist/deploy/<project>/                    ready-to-copy trees (only with --no-package)

Projects (all seven):

    sentinel   auth_server/ audit_server/ terminal/ airlock_controller/
               (each folder is one machine's filesystem root)
    cardkey    server/ terminal/   (each folder is one machine's root)
    pylib      usr/pkgs/python/    (the psh package store path)
    pyroet-os  startup.lua system/ recovery/ etc/install.set pkgs/ ota/ docs/
               (the pocket computer's root filesystem, unzip straight to /)
    pyromputer-os  pyromputer-os/tools/release.py
    dcnet          pyromputer-os/tools/release_dcnet.py
    rpv1           rpv1/poc/build-dist.ps1 (PowerShell; staging dist/build/rpv1)

Usage:
    python tools/build_release.py                         # all seven -> dist/release
    python tools/build_release.py --project cardkey       # one project
    python tools/build_release.py --project dcnet --project rpv1
    python tools/build_release.py --clean                 # clear managed dist/ artifacts, then build all
    python tools/build_release.py --project rpv1 --no-package
                                                          # deployment tree only, no zip/index update
    python tools/build_release.py --no-package --project dcnet --deploy-dir D:/deploy
"""
from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

import release_pack

VERSIONS = {
    "sentinel": "2.0.0",
    "cardkey": "2.0.0",
    "pylib": "1.0.0",
    "pyroet-os": "1.0.0",
    "rpv1": "1.0.0",
}
PROJECTS = ["sentinel", "cardkey", "pylib", "pyroet-os", "pyromputer-os", "dcnet", "rpv1"]

# ---------------------------------------------------------------------------
# sentinel / cardkey: role folder -> {production path: repository source}
#
# The mappings are the deployment tables in sentinel/README.md (sections 2.1,
# 2.2, 2.3, 14.1) and cardkey/README.md (section 2).  Files that are generated
# on the machine at runtime (databases, keys, ids, logs, payload) are not
# shipped.  The terminal PSK is per-machine and written by the auth server's
# "Write Client + Key to Disk" console action, so no psk.txt is shipped.
# ---------------------------------------------------------------------------
ROLE_LAYOUTS = {
    "sentinel": {
        "auth_server": {
            "startup.lua": "auth_server/startup.lua",
            "sha256.lua": "common/sha256.lua",
            "auth/server_crypto.lua": "auth_server/auth/server_crypto.lua",
            "auth/terminal_keys.lua": "auth_server/auth/terminal_keys.lua",
            "auth/client_bundle.lua": "auth_server/auth/client_bundle.lua",
            "auth/user_manager.lua": "terminal/auth/user_manager.lua",
            "auth/role_policy.lua": "common/role_policy.lua",
            "system/auth_server.lua": "auth_server/system/auth_server.lua",
            "system/user_admin.lua": "auth_server/system/user_admin.lua",
            "setup_root.lua": "setup_root.lua",
        },
        "audit_server": {
            "startup.lua": "audit_server/startup.lua",
            "sha256.lua": "common/sha256.lua",
            "auth/server_crypto.lua": "auth_server/auth/server_crypto.lua",
            "auth/terminal_keys.lua": "auth_server/auth/terminal_keys.lua",
            "auth/role_policy.lua": "common/role_policy.lua",
            "auth/audit_config.lua": "audit_server/auth/audit_config.lua",
            "system/audit_server.lua": "audit_server/system/audit_server.lua",
        },
        "terminal": {
            "startup.lua": "terminal/startup.lua",
            "sha256.lua": "common/sha256.lua",
            "auth/role_policy.lua": "common/role_policy.lua",
            "auth/login.lua": "terminal/auth/login.lua",
            "auth/login_client.lua": "terminal/auth/login_client.lua",
            "auth/psk.lua": "terminal/auth/psk.lua",
            "auth/session.lua": "terminal/auth/session.lua",
            "auth/terminal_id.txt": "terminal/auth/terminal_id.txt",
            "system/sandbox.lua": "terminal/system/sandbox.lua",
            "system/netcheck.lua": "terminal/system/netcheck.lua",
            "system/audit.lua": "terminal/system/audit.lua",
            "system/kernel.lua": "terminal/system/kernel.lua",
            "system/ui.lua": "terminal/system/ui.lua",
            "system/airlock_client.lua": "terminal/system/airlock_client.lua",
            "system/airlock_ui.lua": "terminal/system/airlock_ui.lua",
        },
        "airlock_controller": {
            "startup.lua": "airlock/controller/startup.lua",
            "sha256.lua": "common/sha256.lua",
            "auth/server_crypto.lua": "auth_server/auth/server_crypto.lua",
            "auth/terminal_keys.lua": "auth_server/auth/terminal_keys.lua",
            "auth/role_policy.lua": "common/role_policy.lua",
            "auth/airlock_config.lua": "airlock/controller/auth/airlock_config.lua",
            "system/airlock_state.lua": "airlock/controller/system/airlock_state.lua",
            "system/airlock_controller.lua": "airlock/controller/system/airlock_controller.lua",
        },
    },
    "cardkey": {
        "server": {
            "startup.lua": "server/startup.lua",
            "sha256.lua": "common/sha256.lua",
            "cardkey_mode.lua": "common/cardkey_mode.lua",
            "auth/cardkey_config.lua": "server/auth/cardkey_config.lua",
            "auth/cardkey_store.lua": "server/auth/cardkey_store.lua",
            "system/cardkey_server.lua": "server/system/cardkey_server.lua",
            "system/disk_writer.lua": "server/system/disk_writer.lua",
            "system/cardkey_admin.lua": "server/system/cardkey_admin.lua",
        },
        "terminal": {
            "startup.lua": "terminal/startup.lua",
            "cardkey_mode.lua": "common/cardkey_mode.lua",
            "auth/cardkey_client.lua": "terminal/auth/cardkey_client.lua",
            "auth/cardkey_login.lua": "terminal/auth/cardkey_login.lua",
            "auth/session.lua": "terminal/auth/session.lua",
            "system/netcheck.lua": "terminal/system/netcheck.lua",
            "system/sandbox.lua": "terminal/system/sandbox.lua",
            "system/kernel.lua": "terminal/system/kernel.lua",
            "system/ui.lua": "terminal/system/ui.lua",
        },
    },
}


def _doc_files(repo: Path, project: str):
    """Documentation files carried at the package root."""
    out = [repo / "LICENSE"]
    readme = repo / project / "README.md"
    if readme.is_file():
        out.append(readme)
    return out


def _write_package(out: Path, name: str, fill) -> Path:
    """Write out/name through a temporary file so a failed build leaves no half zip."""
    out.mkdir(parents=True, exist_ok=True)
    dest = out / name
    tmp = out / (".%s.tmp" % name)
    try:
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            fill(zf)
        os.replace(tmp, dest)
    finally:
        if tmp.exists():
            tmp.unlink()
    return dest


def _stage_tree(dest: Path, entries) -> Path:
    """Write deployment files straight to a directory tree (no archive)."""
    dest = Path(dest)
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.parent / (".%s.tmp" % dest.name)
    if tmp.exists():
        shutil.rmtree(tmp)
    try:
        for arc, src in entries:
            target = tmp / arc
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, target)
        if dest.exists():
            shutil.rmtree(dest)
        os.replace(tmp, dest)
    finally:
        if tmp.exists():
            shutil.rmtree(tmp)
    return dest


def _role_entries(repo: Path, project: str):
    src_root = repo / project
    if not src_root.is_dir():
        raise SystemExit(f"missing source tree: {src_root}")
    license_file = repo / "LICENSE"
    if not license_file.is_file():
        raise SystemExit(f"missing LICENSE: {license_file}")

    layout = ROLE_LAYOUTS[project]
    # Check every source before opening the archive, so a typo is a build error.
    for role in sorted(layout):
        for arc, rel in layout[role].items():
            if not (src_root / rel).is_file():
                raise SystemExit(f"{project}: missing deployment source {role}/{arc} <- {rel}")

    entries = []
    for role in sorted(layout):
        for arc in sorted(layout[role]):
            entries.append((role + "/" + arc, src_root / layout[role][arc]))
    for doc in _doc_files(repo, project):
        entries.append((doc.name, doc))
    return entries


def build_roles(repo: Path, out: Path, project: str) -> Path:
    dest = out / f"{project}-v{VERSIONS[project]}.zip"
    entries = _role_entries(repo, project)

    def fill(zf):
        for arc, src in entries:
            release_pack.add_file(zf, src, arc)

    return _write_package(out, dest.name, fill)


def _pylib_entries(repo: Path):
    src = repo / "pylib" / "pkg"
    if not (src / "manifest").is_file():
        raise SystemExit(f"missing pylib package manifest: {src / 'manifest'}")
    name = None
    for line in (src / "manifest").read_text(encoding="utf-8").splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "name":
            name = value.strip()
            break
    if not name:
        raise SystemExit("pylib: manifest carries no name")
    name = name.strip()
    entries = []
    for path in sorted((p for p in src.rglob("*") if p.is_file()),
                       key=lambda p: p.relative_to(src).as_posix()):
        entries.append((f"usr/pkgs/{name}/" + path.relative_to(src).as_posix(), path))
    for doc in _doc_files(repo, "pylib"):
        entries.append((doc.name, doc))
    return entries


def build_pylib(repo: Path, out: Path) -> Path:
    """The psh package store path: usr/pkgs/<manifest name>/..."""
    dest = out / f"pylib-v{VERSIONS['pylib']}.zip"
    entries = _pylib_entries(repo)

    def fill(zf):
        for arc, path in entries:
            release_pack.add_file(zf, path, arc)

    return _write_package(out, dest.name, fill)


def _pyroet_entries(repo: Path):
    """The pocket computer's runtime root, ready to unzip at /.

    Repository -> runtime mapping (pyroet-os/README.md section 2.3):
        startup.lua                -> /startup.lua
        system/**                  -> /system/**
        recovery/**                -> /recovery/**
        ota/**                     -> /ota/** (optional publisher side)
        install.set                -> /etc/install.set
        examples/<name>.app        -> /pkgs/<name>.app (optional sample packages)
        README/INSTALL/DECISIONS/P6-design/examples README -> /docs/*
    Development material (tests/, tools/) stays out.
    """
    src = repo / "pyroet-os"
    if not src.is_dir():
        raise SystemExit(f"missing source tree: {src}")
    if not (repo / "LICENSE").is_file():
        raise SystemExit(f"missing LICENSE: {repo / 'LICENSE'}")

    entries = [("startup.lua", src / "startup.lua")]

    def add_tree(root: Path, prefix: str, exclude=None):
        for path in sorted((p for p in root.rglob("*") if p.is_file()),
                           key=lambda p: p.relative_to(root).as_posix()):
            rel = path.relative_to(root).as_posix()
            if exclude is not None and exclude(rel):
                continue
            entries.append((prefix + rel, path))

    add_tree(src / "system", "system/")
    add_tree(src / "recovery", "recovery/")
    add_tree(src / "ota", "ota/")
    entries.append(("etc/install.set", src / "install.set"))
    add_tree(src / "examples", "pkgs/", exclude=lambda rel: rel == "README.txt")
    entries += [
        ("docs/README.md", src / "README.md"),
        ("docs/INSTALL.txt", src / "INSTALL.txt"),
        ("docs/DECISIONS.md", src / "DECISIONS.md"),
        ("docs/P6-design.md", src / "P6-design.md"),
        ("docs/EXAMPLES.txt", src / "examples" / "README.txt"),
        ("LICENSE", repo / "LICENSE"),
    ]
    return entries


def build_pyroet(repo: Path, out: Path) -> Path:
    dest = out / f"pyroet-os-v{VERSIONS['pyroet-os']}.zip"
    entries = _pyroet_entries(repo)

    def fill(zf):
        for arc, path in entries:
            release_pack.add_file(zf, path, arc)

    return _write_package(out, dest.name, fill)


def stage_direct(repo: Path, target: Path, project: str) -> Path:
    """Write one of the four directly-built projects as a plain deploy tree."""
    if project in ROLE_LAYOUTS:
        entries = _role_entries(repo, project)
    elif project == "pylib":
        entries = _pylib_entries(repo)
    elif project == "pyroet-os":
        entries = _pyroet_entries(repo)
    else:
        raise SystemExit("no direct stager for %s" % project)
    return _stage_tree(target, entries)


BUILDERS = {
    "sentinel": lambda repo, out: build_roles(repo, out, "sentinel"),
    "cardkey": lambda repo, out: build_roles(repo, out, "cardkey"),
    "pylib": build_pylib,
    "pyroet-os": build_pyroet,
}


def report(dest: Path) -> None:
    with zipfile.ZipFile(dest) as zf:
        members = zf.namelist()
    top = sorted({name.split("/", 1)[0] for name in members})
    print(f"{dest}  {dest.stat().st_size} B  sha256={release_pack.sha256_file(dest)}  files={len(members)}  top={top}")


def _manifest_version(path: Path) -> str:
    for line in path.read_text(encoding="utf-8").splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "version" and value.strip():
            return value.strip()
    raise SystemExit("missing version in %s" % path)


def run_external(repo: Path, out: Path, project: str, notes_out=None,
                 no_package=False, deploy_target=None) -> Path:
    """Delegate a project that keeps its own builder, into the unified tree."""
    if project == "pyromputer-os":
        cmd = [sys.executable, str(repo / "pyromputer-os" / "tools" / "release.py"),
               "--out", str(out)]
        if no_package:
            cmd += ["--no-package", "--deploy-dir", str(deploy_target)]
            dest = Path(deploy_target)
        else:
            dest = out / "pyromputer-os.zip"
    elif project == "dcnet":
        cmd = [sys.executable, str(repo / "pyromputer-os" / "tools" / "release_dcnet.py"),
               "--out", str(out)]
        if notes_out:
            cmd += ["--notes-out", notes_out]
        if no_package:
            cmd += ["--no-package", "--deploy-dir", str(deploy_target)]
            dest = Path(deploy_target)
        else:
            version = _manifest_version(repo / "pyromputer-os" / "tools" / "pkgs" / "dcnet" / "manifest")
            dest = out / ("dcnet-v%s.zip" % version)
    elif project == "rpv1":
        shell = shutil.which("pwsh") or shutil.which("powershell")
        if not shell:
            raise SystemExit("rpv1 build needs PowerShell (pwsh or powershell) on PATH")
        cmd = [shell, "-NoProfile", "-File", str(repo / "rpv1" / "poc" / "build-dist.ps1"),
               "-OutDir", str(out)]
        if no_package:
            cmd += ["-NoPackage", "-StageDir", str(deploy_target)]
            dest = Path(deploy_target)
        else:
            dest = out / ("rpv1-v%s.zip" % VERSIONS["rpv1"])
    else:
        raise SystemExit("unknown project: %s" % project)
    print("build: %s" % " ".join(cmd))
    subprocess.run(cmd, cwd=str(repo), check=True)
    if no_package:
        if not dest.is_dir():
            raise SystemExit("%s builder did not produce deployment tree %s" % (project, dest))
    elif not dest.is_file():
        raise SystemExit("%s builder did not produce %s" % (project, dest))
    return dest


def write_index(out: Path) -> Path:
    """Write one checksum index for every package in the unified release dir."""
    index = out.parent / "SHA256SUMS.txt"
    lines = ["%s  %s" % (release_pack.sha256_file(p), p.name)
             for p in sorted(out.glob("*.zip"), key=lambda path: path.name)]
    index.write_text("\n".join(lines) + "\n", encoding="ascii", newline="\n")
    return index


def report_stage(dest: Path) -> None:
    files = [p for p in dest.rglob("*") if p.is_file()]
    tops = sorted({p.relative_to(dest).parts[0] for p in files})
    print(f"{dest}  {sum(p.stat().st_size for p in files)} B  files={len(files)}  mode=deployment-tree  top={tops}")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="build every project's one release package into the unified dist/ tree")
    parser.add_argument("--project", action="append", choices=PROJECTS,
                        help="project to build (repeatable; default: all seven)")
    parser.add_argument("--out", default="dist/release",
                        help="release output directory (default: <repo>/dist/release)")
    parser.add_argument("--repo", default=".", help="repository root (default: .)")
    parser.add_argument("--clean", action="store_true",
                        help="clear managed dist outputs first (with --no-package only dist/deploy), then rebuild")
    parser.add_argument("--notes-out", default=None,
                        help="dcnet only: optional path for the GitHub release body")
    parser.add_argument("--no-package", "--skip-package", action="store_true",
                        dest="no_package",
                        help="deployment mode: write ready-to-copy trees under dist/deploy/<project>/; create/update no zip and no checksum index")
    parser.add_argument("--deploy-dir", default="dist/deploy",
                        help="root for --no-package deployment trees (default: <repo>/dist/deploy)")
    args = parser.parse_args()

    repo = Path(args.repo).resolve()
    out = (repo / args.out).resolve() if not Path(args.out).is_absolute() else Path(args.out)
    deploy_root = (repo / args.deploy_dir).resolve() if not Path(args.deploy_dir).is_absolute() else Path(args.deploy_dir)
    if args.clean:
        if args.no_package:
            # Deployment-only mode never touches release packages or the index.
            if deploy_root.exists():
                shutil.rmtree(deploy_root)
        else:
            dist_root = (repo / "dist").resolve()
            try:
                out.relative_to(dist_root)
            except ValueError:
                raise SystemExit("--clean only applies to an output inside %s" % dist_root)
            # Only remove the artifact-manager directories; unrelated local
            # files under dist/ (for example old test images) are left alone.
            for managed in (dist_root / "release", dist_root / "build", dist_root / "deploy"):
                if managed.exists():
                    shutil.rmtree(managed)
            index = dist_root / "SHA256SUMS.txt"
            if index.exists():
                index.unlink()
    if not args.no_package:
        out.mkdir(parents=True, exist_ok=True)

    selected = args.project or PROJECTS
    for project in selected:
        if args.no_package:
            target = deploy_root / project
            if project in BUILDERS:
                dest = stage_direct(repo, target, project)
            else:
                dest = run_external(repo, out, project, args.notes_out,
                                    no_package=True, deploy_target=target)
            report_stage(dest)
        elif project in BUILDERS:
            dest = BUILDERS[project](repo, out)
            report(dest)
        else:
            dest = run_external(repo, out, project, args.notes_out)
            report(dest)
    if args.no_package:
        print("deployment trees: %s (%d project(s); no packages written, %s and its checksum index untouched)"
              % (deploy_root, len(selected), out))
    else:
        index = write_index(out)
        print("index: %s (%d package(s) in %s)" % (index, len(list(out.glob("*.zip"))), out))


if __name__ == "__main__":
    main()
