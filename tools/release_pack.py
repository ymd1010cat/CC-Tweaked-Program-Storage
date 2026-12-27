#!/usr/bin/env python3
"""Shared helpers for the one-project-one-package release builds.

Every release artifact is a single zip.  The directories inside the zip are the
production deployment layout: each directory is one machine, one medium or one
ready-to-install package, and the relative paths below it are the paths those
files occupy on the real machine.

The writers here keep archives reproducible: members are sorted, timestamps are
fixed to 1980-01-01 00:00:00, modes are 0644 and the zip metadata does not depend
on the host OS.  Building the same tree twice therefore gives the same bytes.
"""
from __future__ import annotations

import hashlib
import zipfile
from pathlib import Path
from typing import Callable, Iterable, Optional

FIXED_TIME = (1980, 1, 1, 0, 0, 0)


def _info(arcname: str, mode: int = 0o644) -> zipfile.ZipInfo:
    info = zipfile.ZipInfo(arcname, FIXED_TIME)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.create_system = 3          # Unix, on every host that runs the build
    info.external_attr = mode << 16
    return info


def add_bytes(zf: zipfile.ZipFile, arcname: str, data: bytes,
              mode: int = 0o644) -> None:
    zf.writestr(_info(arcname, mode), data, compresslevel=9)


def add_file(zf: zipfile.ZipFile, src: Path, arcname: str,
             mode: int = 0o644) -> None:
    add_bytes(zf, arcname, Path(src).read_bytes(), mode)


def _walk(root: Path, exclude: Optional[Callable[[str], bool]]):
    root = Path(root)
    entries = []
    for path in root.rglob("*"):
        if not path.is_file():
            continue
        rel = path.relative_to(root).as_posix()
        if exclude is not None and exclude(rel):
            continue
        entries.append((rel, path))
    entries.sort(key=lambda item: item[0])
    return entries


def add_tree(zf: zipfile.ZipFile, root: Path, prefix: str = "",
             exclude: Optional[Callable[[str], bool]] = None) -> int:
    """Add every file below root as prefix + relative path; return the count."""
    root = Path(root)
    if not root.is_dir():
        raise SystemExit("release_pack: missing directory: %s" % root)
    if prefix and not prefix.endswith("/"):
        prefix += "/"
    count = 0
    for rel, path in _walk(root, exclude):
        add_file(zf, path, prefix + rel)
        count += 1
    return count


def write_zip(dest: Path, root: Path, entries: Iterable[str] = (),
              exclude: Optional[Callable[[str], bool]] = None) -> Path:
    """Write root's files (plus optional extra entries) to dest as one package.

    entries are top-level member names that are not below root (for example a
    repository LICENSE placed at the package root).
    """
    dest = Path(dest)
    root = Path(root)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for _, path in _walk(root, exclude):
            add_file(zf, path, path.relative_to(root).as_posix())
        for item in entries:
            item = Path(item)
            add_file(zf, item, item.name)
    return dest


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def tree_fingerprint(root: Path,
                     exclude: Optional[Callable[[str], bool]] = None) -> str:
    """Content hash of a directory tree (relative paths + file bytes)."""
    digest = hashlib.sha256()
    for rel, path in _walk(Path(root), exclude):
        digest.update(rel.encode("utf-8"))
        digest.update(b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
        digest.update(b"\n")
    return digest.hexdigest()
