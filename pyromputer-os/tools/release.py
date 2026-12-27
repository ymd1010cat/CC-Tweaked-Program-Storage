#!/usr/bin/env python3
"""release.py - build the Pyromputer OS release as ONE deployment package.

    python pyromputer-os/tools/release.py --out DIR
    python pyromputer-os/tools/release.py --no-package [--deploy-dir DIR]

Build rule: one project, one package.  The default output is
<repository>/dist/release/pyromputer-os.zip.  The directories inside it are the
production deployment layout -- each one is a target root or an installable
package:

    computer/              the computer's own disk (contents -> computer root)
    system-modules/        the system module medium (contents -> medium root,
                           root carries .pkgsys)
    fonts/part1/           CJK glyph medium 1 (contents -> its medium root)
    fonts/part2/           CJK glyph medium 2 (contents -> its medium root)
    fonts/FONTSET.txt      which part carries what (not copied to a medium)
    gnome/                 the desktop package (-> <store>/usr/pkgs/gnome/)
    pkgserver/             the package server root (contents -> server root)
    resourcepack/psh-cjk-font.zip
                           Minecraft client resource pack, not an in-game file
    no-craftos/computer/   alternate computer disk without usr/cmd/craftos.lua;
                           pair it with the same system-modules/ medium

Development material (tests/, tools/, docs of the repository) is not deployed.
Every run builds from scratch in a temporary directory below --out and only
moves the finished zip into place once the whole package has been assembled and
checked, so a failed build leaves a previous release untouched.

The unified repository entry point is `python tools/build_release.py`
(or `--project pyromputer-os`); it calls this script with --out dist/release.
With --no-package only the finished deployment tree is written (default
<repository>/dist/deploy/pyromputer-os/) and no zip is created or updated.

The build reuses the deployment tools rather than duplicating their rules:
  * tools/twopart.py + tools/deploy.py decide which module goes on the computer
    and which goes on the system module medium, in the package layout the psh
    mount and pkg code read;
  * tools/fontdisk.py lays the CJK glyph shards onto the two font media;
  * tools/pkgs/gnome is the desktop package;
  * the package server's require() closure is resolved statically and checked
    against the staged pkgserver/ tree.

The zip is written by tools/release_pack.py: sorted members, fixed timestamps
and fixed modes, so repeated builds of the same tree are byte-identical.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

TOOLS = os.path.dirname(os.path.abspath(__file__))
UX = os.path.dirname(TOOLS)
REPO = os.path.dirname(UX)

sys.path.insert(0, os.path.join(REPO, "tools"))
import release_pack                                             # noqa: E402

LICENSE = os.path.join(REPO, "LICENSE")
THIRD_PARTY = os.path.join(UX, "THIRD_PARTY_LICENSES")
GNOME_SRC = os.path.join(UX, "tools", "pkgs", "gnome")
PKG_CONF = os.path.join(UX, "etc", "pkg.conf")
TWOPART = os.path.join(TOOLS, "twopart.py")
FONTDISK = os.path.join(TOOLS, "fontdisk.py")
RESPACK = os.path.join(TOOLS, "respack", "make_pack.py")
RPV_SRC = os.path.join(UX, "rpv")

PACKAGE_NAME = "pyromputer-os.zip"
RESOURCE_PACK = "psh-cjk-font.zip"
DEFAULT_DEPLOY_DIR = os.path.join(REPO, "dist", "deploy", "pyromputer-os")

# tools/deploy.py's own bookkeeping inside part1/; never part of the machine.
DEPLOY_MANIFEST = "deploy-manifest.json"

# computer_space_limit's default; the whole point of the two-part split.
COMPUTER_LIMIT = 1000000
# A CraftOS floppy. tools/fontdisk.py refuses a part over it by itself.
FLOPPY = 1228800

# The same expression tools/twopart.py's neighbours use: a require() call whose
# argument is one literal module name. Dynamic requires are not resolvable
# statically and are not treated as names.
REQUIRE_RE = re.compile(
    r"require\s*,?\s*\(?\s*[\"']([A-Za-z0-9_.\-]+)[\"']")

# Modules a CraftOS/CraftOS-PC machine provides, plus the rpv stack, which is
# copied whole rather than by require() name.
EXPECTED_MISSING = {"rednet", "cc.crypto", "rpv"}

PKGSERVER_README = """\
psh package server
==================

This folder is the server side of `pkg install`, plus the data channel daemon:

    pkgserver.lua      the package repository server (channel pkg-repo)
    netd.lua           push/pull/rexec data channel daemon
    lib/               every module those two require, transitively
    rpv/               the RPV1 stack the transport layer loads when enabled
    repo/gnome/        a ready package: the Ubuntu GNOME desktop %(version)s
    etc/pkg.conf.example  the configuration both programs read

RUNNING IT
  Copy the CONTENTS of this folder to the root of the computer that serves
  packages (so that pkgserver.lua is at /pkgserver.lua and lib/ at /lib/).
  Copy etc/pkg.conf.example to /etc/pkg.conf and edit channel, key, repo_dir
  and (optionally) modem. The programs also accept the defaults baked into
  pkgserver.lua when /etc/pkg.conf is absent.

    pkgserver                  serve /repo on channel pkg-repo
    netd                       accept pushes, serve pulls and rexec

ONLINE INSTALL (dedicated blank CraftOS computer with HTTP enabled)
  From the repository's tools/github_install_pkgserver.lua:

    wget run <github_install_pkgserver.lua raw URL> --key=<shared-secret> --transport=rednet --modem=back

  It fetches the runtime server files into memory, writes /etc/pkg.conf and
  /startup.lua last, and refuses existing install files unless --force is
  passed. Use --transport=rpv --rpv-channel=4700 --rpv-side=<side> to match
  RPV1 clients. The full option list is in pyromputer-os/README.md.

  The clients must use the same channel and key. The transport is rednet by
  default; /etc/network.conf can switch it to rpv (transport=rpv), which is
  why rpv/ ships here. rpv and rednet machines cannot talk to each other.

  repo/gnome/ is published under the package name gnome (the directory name is
  the package name; the version is read from its manifest).

LICENSES
  The package root LICENSE is the MITNC-1.1 license of the psh project.
  THIRD_PARTY_LICENSES inside repo/gnome/ carries the SIL Open Font License 1.1
  notices for the font renderings used by the desktop.
"""


class ReleaseError(Exception):
    """A failure the operator has to act on: reported, not tracebacked."""


def fail(message):
    raise ReleaseError(message)


def run_tool(script, argv):
    """Run a project tool and stop on failure."""
    command = [sys.executable, script] + argv
    print("release: %s %s" % (os.path.basename(script), " ".join(argv)))
    result = subprocess.run(command, cwd=UX)
    if result.returncode != 0:
        fail("%s failed (exit %s)"
             % (os.path.basename(script), result.returncode))


def write_text(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="ascii", newline="\n") as handle:
        handle.write(text)


def copy_tree(src_root, dst_root, exclude=None):
    """Copy files below src_root to dst_root; exclude(rel) drops a path."""
    if not os.path.isdir(src_root):
        fail("missing directory: %s" % src_root)
    count = 0
    for dirpath, dirnames, filenames in os.walk(src_root):
        dirnames.sort()
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, src_root).replace(os.sep, "/")
            if exclude is not None and exclude(rel):
                continue
            dst = os.path.join(dst_root, *rel.split("/"))
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            shutil.copyfile(full, dst)
            count += 1
    return count


def tree_measure(root, exclude=None):
    """(bytes, files) of a tree: the sum of the file contents."""
    size, count = 0, 0
    for base, _dirs, files in os.walk(root):
        for name in files:
            full = os.path.join(base, name)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            if exclude is not None and exclude(rel):
                continue
            size += os.path.getsize(full)
            count += 1
    return size, count


def gnome_version():
    """The version the gnome manifest carries."""
    manifest = os.path.join(GNOME_SRC, "manifest")
    if not os.path.isfile(manifest):
        fail("missing gnome manifest: %s" % manifest)
    with open(manifest, "r", encoding="ascii", errors="replace") as handle:
        for line in handle:
            key, _, value = line.partition("=")
            if key.strip() == "version" and value.strip():
                return value.strip()
    fail("gnome manifest carries no version: %s" % manifest)


def module_path(name):
    for candidate in (os.path.join(UX, "lib", name + ".lua"),
                      os.path.join(UX, "rpv", name + ".lua")):
        if os.path.isfile(candidate):
            return candidate
    return None


def static_closure(start_files):
    """Every module reached from the start files by a require() in the source.

    A superset of the load-time closure on purpose: a module that is only
    loaded inside a function is still needed the first time that function runs.
    """
    seen = {}
    todo = list(start_files)
    missing = set()
    while todo:
        name, path = todo.pop()
        if name in seen:
            continue
        seen[name] = path
        with open(path, "r", encoding="ascii", errors="replace") as handle:
            text = handle.read()
        for dep in REQUIRE_RE.findall(text):
            if dep in seen:
                continue
            dep_path = module_path(dep)
            if dep_path is None:
                missing.add(dep)
                continue
            todo.append((dep, dep_path))
    return seen, missing


def build_pkgserver(stage, gnome_version_text):
    """Stage pkgserver/ with its require() closure and verify what was written."""
    pkg = os.path.join(stage, "pkgserver")
    os.makedirs(pkg, exist_ok=True)
    closure, missing = static_closure([
        ("pkgserver", os.path.join(UX, "pkgserver.lua")),
        ("netd", os.path.join(UX, "netd.lua")),
    ])
    unexpected = sorted(missing - EXPECTED_MISSING)
    if unexpected:
        fail("unresolved require(s): " + ", ".join(unexpected))
    rpv_root = os.path.abspath(RPV_SRC)

    def put(src, rel):
        dst = os.path.join(pkg, *rel.split("/"))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copyfile(src, dst)

    put(os.path.join(UX, "pkgserver.lua"), "pkgserver.lua")
    put(os.path.join(UX, "netd.lua"), "netd.lua")
    for name in sorted(closure):
        if name in ("pkgserver", "netd"):
            continue
        src = closure[name]
        # rpv/ is copied whole below, in its own layout: publishing its modules
        # flat would promise names nothing asks for.
        if os.path.dirname(os.path.abspath(src)) == rpv_root:
            continue
        put(src, "lib/" + name + ".lua")
    copy_tree(RPV_SRC, os.path.join(pkg, "rpv"))
    copy_tree(GNOME_SRC, os.path.join(pkg, "repo", "gnome"))
    shutil.copyfile(THIRD_PARTY, os.path.join(pkg, "repo", "gnome", "THIRD_PARTY_LICENSES"))
    put(PKG_CONF, "etc/pkg.conf.example")
    write_text(os.path.join(pkg, "README.txt"),
               PKGSERVER_README % {"version": gnome_version_text})

    # Verification: every require() in the staged server sources must resolve
    # to a file inside pkgserver/, read from disk after it was written.
    names = set()
    for base, _dirs, files in os.walk(pkg):
        for filename in files:
            full = os.path.join(base, filename)
            names.add(os.path.relpath(full, pkg).replace(os.sep, "/"))
    problems = []
    for entry in sorted(names):
        if not entry.endswith(".lua"):
            continue
        with open(os.path.join(pkg, *entry.split("/")), "r",
                  encoding="ascii", errors="replace") as handle:
            text = handle.read()
        for dep in REQUIRE_RE.findall(text):
            if dep in EXPECTED_MISSING:
                continue
            if ("lib/%s.lua" % dep) in names or ("rpv/%s.lua" % dep) in names:
                continue
            if entry.startswith("repo/gnome/"):
                # the gnome package resolves through the installing machine's
                # package path, not through this server
                continue
            problems.append("%s requires %s" % (entry, dep))
    if problems:
        fail("closure check failed:\n  " + "\n  ".join(problems))
    return sorted(closure)


def install_text(sizes):
    """The deployment note carried at the package root."""
    lines = []
    add = lines.append
    add("pyromputer-os release package")
    add("==============================")
    add("")
    add("Built by pyromputer-os/tools/release.py. ONE package carries every")
    add("deployment directory; each directory is a target root or an installable")
    add("package. Sizes are measured when this build was made. A CraftOS computer's")
    add("filesystem is capped by computer_space_limit, %d B by default, and a" % COMPUTER_LIMIT)
    add("CraftOS floppy holds %d B." % FLOPPY)
    add("")
    add("  folder                      bytes  what it is / where it goes")
    add("  -------------------------  ------  ---------------------------------------")
    add("  computer/                 %7d  computer's own disk (contents -> computer root)" % sizes["computer"])
    add("  system-modules/           %7d  system module medium (contents -> medium root)" % sizes["system_modules"])
    add("  fonts/part1/              %7d  CJK glyph medium 1 (contents -> its medium root)" % sizes["fonts"]["part1"])
    add("  fonts/part2/              %7d  CJK glyph medium 2 (contents -> its medium root)" % sizes["fonts"]["part2"])
    add("  gnome/                    %7d  desktop package (-> <store>/usr/pkgs/gnome/)" % sizes["gnome"])
    add("  pkgserver/                %7d  package server root (contents -> server root)" % sizes["pkgserver"])
    add("  resourcepack/             %7d  Minecraft client resource pack psh-cjk-font.zip" % sizes["resourcepack"])
    add("  no-craftos/computer/      %7d  alternate computer disk without the craftos command" % sizes["no_craftos_computer"])
    add("")
    add("WHERE TO COPY EACH FOLDER")
    add("")
    add("  computer/")
    add("      Copy the CONTENTS (startup.lua, firstboot.lua, lib/, usr/, etc/ and")
    add("      the other root files) to the ROOT of the computer's filesystem. On")
    add("      CraftOS-PC a computer is one directory, for example")
    add("      %APPDATA%\\CraftOS-PC\\computer\\<id>. It boots on its own to a login")
    add("      prompt; the machine needs no medium to reach the shell.")
    add("")
    add("  system-modules/")
    add("      Copy the CONTENTS (the .pkgsys marker and usr/) to the ROOT of the")
    add("      removable medium. Not into a subdirectory: the marker is looked for at")
    add("      the medium root. The medium is the SYSTEM MODULE store: the shell's")
    add("      lazy modules live at usr/pkgs/<package>/lib/<module>.lua and mounting")
    add("      the medium puts them on package.path. Without the medium the machine")
    add("      still boots and runs; those modules are the part that goes missing.")
    add("")
    add("  fonts/part1/  and  fonts/part2/")
    add("      Each partN/ is one medium. Copy the CONTENTS of partN/")
    add("      (cc_fonts.marker, fonts/, THIRD_PARTY_LICENSES) to the ROOT of its")
    add("      own medium, one medium per part. The parts are not interchangeable;")
    add("      fonts/FONTSET.txt (package metadata) says which part carries what.")
    add("")
    add("  gnome/")
    add("      This directory is a ready desktop package: gnome/manifest, gnome/bin/")
    add("      and gnome/lib/gnome/. Copy the whole gnome/ directory into a package")
    add("      store's usr/pkgs/: /usr/pkgs/gnome/ on the computer, or")
    add("      <medium>/usr/pkgs/gnome/ on an ordinary store medium.")
    add("")
    add("  pkgserver/")
    add("      Copy the CONTENTS to the ROOT of the computer that serves packages, so")
    add("      pkgserver.lua is at /pkgserver.lua, lib/ at /lib/, rpv/ at /rpv/,")
    add("      repo/gnome/ at /repo/gnome/ and etc/ at /etc/. Then copy")
    add("      etc/pkg.conf.example to /etc/pkg.conf and edit channel, key, repo_dir")
    add("      and (optionally) modem.")
    add("")
    add("  resourcepack/psh-cjk-font.zip")
    add("      Minecraft CLIENT resource pack (pack_format 15 = 1.20.1): replaces")
    add("      the 128-191 subpixel block range with this system's CJK glyphs.")
    add("      Only lang zh needs it. Put it into <minecraft>/resourcepacks/ and")
    add("      enable it in Options > Resource Packs. Do NOT unpack it into any")
    add("      in-game computer. The in-game glyphs are fonts/part1 and part2 above.")
    add("")
    add("  no-craftos/computer/")
    add("      The alternate computer disk built without usr/cmd/craftos.lua: the")
    add("      craftos command does not exist on it. Copy its CONTENTS to the ROOT")
    add("      of the computer's filesystem and use the SAME system-modules/ medium")
    add("      as the normal build (the modules half is identical; verified at")
    add("      build time). Use computer/ when the craftos command is wanted.")
    add("")
    add("LICENSES")
    add("  LICENSE at the package root is the MITNC-1.1 license of the psh project")
    add("  (Copyright (c) 2026 ymd1010cat).")
    add("")
    add("  THIRD_PARTY_LICENSES is the SIL Open Font License 1.1 notice for Noto")
    add("  Sans SC, the font the CJK glyph renderings are derived from. It is")
    add("  included in each font medium root (fonts/part1/, fonts/part2/), inside")
    add("  the gnome package (gnome/) and inside pkgserver/repo/gnome/. The font")
    add("  software itself is not redistributed; the bitmap data derived from it")
    add("  is. Full texts: LICENSE (MITNC-1.1) and THIRD_PARTY_LICENSES (OFL 1.1).")
    add("")
    return "\n".join(lines)


def build(out, no_package=False, deploy_dir=None):
    if not os.path.isfile(LICENSE):
        fail("missing repository LICENSE: %s" % LICENSE)
    if not os.path.isfile(THIRD_PARTY):
        fail("missing THIRD_PARTY_LICENSES: %s" % THIRD_PARTY)

    if no_package:
        deploy_dir = os.path.abspath(deploy_dir or DEFAULT_DEPLOY_DIR)
        work_parent = os.path.dirname(deploy_dir)
    else:
        os.makedirs(out, exist_ok=True)
        work_parent = out
    os.makedirs(work_parent, exist_ok=True)
    work = tempfile.mkdtemp(prefix=".release-", dir=work_parent)
    try:
        stage = os.path.join(work, "stage")
        os.makedirs(stage)

        # The two standard deployment halves, straight from twopart.py (which
        # asks tools/deploy.py for the split).
        twopart_dir = os.path.join(work, "twopart")
        run_tool(TWOPART, ["--out", twopart_dir])
        part1 = os.path.join(twopart_dir, "part1")
        part2 = os.path.join(twopart_dir, "part2")
        copy_tree(part1, os.path.join(stage, "computer"),
                  exclude=lambda rel: rel == DEPLOY_MANIFEST)
        copy_tree(part2, os.path.join(stage, "system-modules"))
        if not os.path.isfile(os.path.join(stage, "system-modules", ".pkgsys")):
            fail("twopart output has no .pkgsys marker at the medium root")

        # Same installation without the craftos command: another computer
        # disk half, same modules half.
        nocraftos_dir = os.path.join(work, "twopart-no-craftos")
        run_tool(TWOPART, ["--out", nocraftos_dir, "--without-craftos"])
        nc_part1 = os.path.join(nocraftos_dir, "part1")
        nc_part2 = os.path.join(nocraftos_dir, "part2")
        normal_craftos = os.path.isfile(os.path.join(part1, "usr", "cmd", "craftos.lua"))
        variant_craftos = os.path.isfile(os.path.join(nc_part1, "usr", "cmd", "craftos.lua"))
        if not normal_craftos or variant_craftos:
            fail("no-craftos variant is wrong: normal has craftos=%s, variant has craftos=%s"
                 % (normal_craftos, variant_craftos))
        craftos_rel = "usr/cmd/craftos.lua"
        fp_normal = release_pack.tree_fingerprint(
            part1, exclude=lambda rel: rel in (DEPLOY_MANIFEST, craftos_rel))
        fp_variant = release_pack.tree_fingerprint(
            nc_part1, exclude=lambda rel: rel == DEPLOY_MANIFEST)
        if fp_normal != fp_variant:
            fail("no-craftos computer half differs from the normal one by more than " + craftos_rel)
        if release_pack.tree_fingerprint(part2) != release_pack.tree_fingerprint(nc_part2):
            fail("no-craftos modules half differs from the normal modules half")
        copy_tree(nc_part1, os.path.join(stage, "no-craftos", "computer"),
                  exclude=lambda rel: rel == DEPLOY_MANIFEST)

        # The CJK glyph media.
        fonts_dir = os.path.join(work, "fonts")
        run_tool(FONTDISK, ["--set-out", fonts_dir])
        parts = []
        for name in sorted(os.listdir(fonts_dir)):
            path = os.path.join(fonts_dir, name)
            if os.path.isdir(path) and re.fullmatch(r"part[0-9]+", name):
                parts.append(name)
        if parts != ["part1", "part2"]:
            fail("expected the two font media part1/ and part2/, got: %s"
                 % ", ".join(parts))
        for part in parts:
            dst = os.path.join(stage, "fonts", part)
            copy_tree(os.path.join(fonts_dir, part), dst)
            # fontdisk.py does not copy the notices: every medium root carries them.
            shutil.copyfile(THIRD_PARTY, os.path.join(dst, "THIRD_PARTY_LICENSES"))
        fontset = os.path.join(fonts_dir, "FONTSET.txt")
        if os.path.isfile(fontset):
            # fontdisk.py prints its own temporary build paths into the
            # CraftOS-PC --mount-rw example lines. Those paths change every
            # run and are host-specific, so the package copy names the
            # package-relative directories instead; everything else is kept
            # verbatim. Without this the zip bytes change on every rebuild.
            with open(fontset, "r", encoding="ascii", newline="") as handle:
                text = handle.read().replace("\r\n", "\n")
            for part in parts:
                text = text.replace(os.path.join(fonts_dir, part),
                                    "<package>/fonts/" + part)
            text = text.replace(fonts_dir, "<package>/fonts")
            if work in text or out in text:
                fail("fonts/FONTSET.txt still carries host build paths")
            write_text(os.path.join(stage, "fonts", "FONTSET.txt"), text)

        # The desktop package.
        copy_tree(GNOME_SRC, os.path.join(stage, "gnome"))
        shutil.copyfile(THIRD_PARTY, os.path.join(stage, "gnome", "THIRD_PARTY_LICENSES"))

        # The package server.
        version = gnome_version()
        closure = build_pkgserver(stage, version)

        # The Minecraft client resource pack; it belongs to the psh package and
        # is not part of any in-game computer image.
        resource_pack = os.path.join(work, RESOURCE_PACK)
        run_tool(RESPACK, ["--out", resource_pack, "--quiet"])
        if not os.path.isfile(resource_pack):
            fail("resource pack was not produced: %s" % resource_pack)
        rp_dir = os.path.join(stage, "resourcepack")
        os.makedirs(rp_dir, exist_ok=True)
        shutil.copyfile(resource_pack, os.path.join(rp_dir, RESOURCE_PACK))

        # Root documents.
        shutil.copyfile(LICENSE, os.path.join(stage, "LICENSE"))
        shutil.copyfile(os.path.join(UX, "README.md"), os.path.join(stage, "README.md"))

        sizes = {
            "computer": tree_measure(os.path.join(stage, "computer"))[0],
            "system_modules": tree_measure(os.path.join(stage, "system-modules"))[0],
            "fonts": {part: tree_measure(os.path.join(stage, "fonts", part))[0]
                      for part in parts},
            "gnome": tree_measure(os.path.join(stage, "gnome"))[0],
            "pkgserver": tree_measure(os.path.join(stage, "pkgserver"))[0],
            "resourcepack": os.path.getsize(os.path.join(rp_dir, RESOURCE_PACK)),
            "no_craftos_computer": tree_measure(os.path.join(stage, "no-craftos", "computer"))[0],
        }
        if sizes["computer"] > COMPUTER_LIMIT:
            fail("computer half is %d B, over computer_space_limit %d B"
                 % (sizes["computer"], COMPUTER_LIMIT))
        if sizes["no_craftos_computer"] > COMPUTER_LIMIT:
            fail("no-craftos computer half is %d B, over computer_space_limit %d B"
                 % (sizes["no_craftos_computer"], COMPUTER_LIMIT))
        write_text(os.path.join(stage, "INSTALL.txt"), install_text(sizes))

        if no_package:
            # Deployment mode: keep the finished production-layout tree and
            # write no zip at all. Publish it only after everything succeeded.
            if os.path.isdir(deploy_dir):
                shutil.rmtree(deploy_dir)
            elif os.path.exists(deploy_dir):
                os.remove(deploy_dir)
            shutil.move(stage, deploy_dir)
            final = deploy_dir
        else:
            # One package; move it into place only after everything succeeded.
            tmp_zip = os.path.join(work, PACKAGE_NAME)
            release_pack.write_zip(tmp_zip, stage)
            final = os.path.join(out, PACKAGE_NAME)
            os.replace(tmp_zip, final)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    if no_package:
        print("release: deployment tree %s (no package written)" % final)
        print("  computer %d B, system-modules %d B, fonts part1 %d B part2 %d B, gnome %d B, pkgserver %d B"
              % (sizes["computer"], sizes["system_modules"], sizes["fonts"]["part1"],
                 sizes["fonts"]["part2"], sizes["gnome"], sizes["pkgserver"]))
        return final
    with zipfile.ZipFile(final) as zf:
        members = zf.namelist()
    print("release: %s  %d B  sha256=%s  files=%d"
          % (final, os.path.getsize(final), release_pack.sha256_file(final), len(members)))
    print("  computer %d B, system-modules %d B, fonts part1 %d B part2 %d B, gnome %d B, pkgserver %d B"
          % (sizes["computer"], sizes["system_modules"], sizes["fonts"]["part1"],
             sizes["fonts"]["part2"], sizes["gnome"], sizes["pkgserver"]))
    print("  pkgserver closure: %d modules (%s)"
          % (len(closure) - 2,
             " ".join(n for n in closure if n not in ("pkgserver", "netd"))))
    return final


def main(argv):
    parser = argparse.ArgumentParser(
        description="build the Pyromputer OS release as one deployment package")
    parser.add_argument(
        "--out", default=os.path.join(REPO, "dist", "release"),
        help="directory to write %s in (default: <repository>/dist/release)" % PACKAGE_NAME)
    parser.add_argument("--no-package", action="store_true",
                        help="write only the deployment tree (default dist/deploy/pyromputer-os), no zip")
    parser.add_argument("--deploy-dir", default=DEFAULT_DEPLOY_DIR,
                        help="deployment tree directory used with --no-package")
    args = parser.parse_args(argv)
    try:
        build(os.path.abspath(args.out), no_package=args.no_package,
              deploy_dir=args.deploy_dir)
    except ReleaseError as exc:
        print("release: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
