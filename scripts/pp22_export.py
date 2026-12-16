"""ProPresenter 22 workspace -> Git-friendly files.

Reads the workspace database (a copy, never the live file), keeps only
shared content (scope 0), and writes one readable JSON file per document
plus the binary Loro snapshot needed for future merging.

A document file is rewritten only when its content actually changed, so
merely viewing playlists/presentations produces no Git changes.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
from pathlib import Path

import loro

DB_FILES = ("workspace-v1.sqlite3", "workspace-v1.sqlite3-wal", "workspace-v1.sqlite3-shm")
BAD = re.compile(r'[<>:"|?*\x00-\x1f]')


def safe_rel(path: str) -> str:
    parts = []
    for part in path.replace("\\", "/").split("/"):
        part = BAD.sub("_", part).rstrip(" .")
        if part in ("", ".", ".."):
            part = "_"
        parts.append(part)
    return "/".join(parts)


def copy_db(store: Path, tmp: Path) -> Path:
    for name in DB_FILES:
        src = store / name
        if src.exists():
            # open with shared read so a running ProPresenter is not disturbed
            with open(src, "rb") as fi, open(tmp / name, "wb") as fo:
                shutil.copyfileobj(fi, fo, 1024 * 1024)
    return tmp / DB_FILES[0]


def canonical(value) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, indent=1, default=str) + "\n"


PLAYLIST_KINDS = {"PlaylistLibrary": "presentation", "PlaylistMedia": "media", "PlaylistAudio": "audio"}


def split_playlists(kind: str, value: dict) -> tuple[dict, dict[str, dict]]:
    """Split one playlist document into a skeleton (folders/playlists and their order)
    plus one file per playlist holding its items, so Git shows which playlist changed."""
    base = f"playlists/{PLAYLIST_KINDS[kind]}"
    parts: dict[str, dict] = {}

    def walk(node, folder):
        if not isinstance(node, dict):
            return node
        meta = node.get("meta") or {}
        tag = (meta.get("Kind") or {}).get("__tag")
        name = meta.get("name") or ""
        if tag == "playlist":
            rel = f"{base}/{folder + '/' if folder else ''}{safe_rel(name or 'untitled')}.json"
            if rel in parts:  # same name in the same folder
                rel = rel[:-5] + f".{str(meta.get('uuid', ''))[:8].lower()}.json"
            parts[rel] = node
            out = {k: v for k, v in node.items() if k != "children"}
            out["items_file"] = rel
            return out
        out = dict(node)
        if "children" in node:
            sub = f"{folder}/{safe_rel(name)}" if (folder or name) else ""
            out["children"] = [walk(c, sub.strip("/")) for c in node["children"]]
        return out

    root = value.get("root", value)
    skel_root = dict(root)
    skel_root["playlists"] = [walk(n, "") for n in root.get("playlists", [])]
    skeleton = dict(value)
    if "root" in value:
        skeleton["root"] = skel_root
    else:
        skeleton = skel_root
    return skeleton, parts


def doc_file(kind: str, core_path: str | None, doc_id: str) -> str:
    if kind == "Presentation" and core_path:
        return f"presentations/{safe_rel(core_path)}.json"
    if core_path:
        return f"{safe_rel(kind.lower())}/{safe_rel(core_path)}.json"
    return f"settings/{safe_rel(kind)}.json"


def export(workspace: Path, out: Path, full: bool = False) -> dict:
    store = workspace / "DocumentStore"
    if not (store / DB_FILES[0]).exists():
        raise SystemExit(f"workspace database not found: {store}")
    out.mkdir(parents=True, exist_ok=True)
    (out / "loro").mkdir(exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="pp22-") as td:
        db = copy_db(store, Path(td))
        con = sqlite3.connect(db)
        rows = con.execute(
            "select hex(document_id), kind, core_path, snapshot from workspace_streams "
            "where scope = 0 and availability = 0 order by kind, core_path"
        ).fetchall()
        con.close()

    # Fast path: a document whose snapshot bytes equal the stored loro/<id>.loro was exported from exactly
    # these bytes last time, so its JSON files are already right -> reuse the previous index entry instead of
    # decoding it again (decoding all ~460 docs took ~4.5 s of a ~7 s sync on HCC-SUB-PC).
    prev: dict[str, dict] = {}
    idx_path = out / "index.json"
    if not full and idx_path.exists():
        try:
            prev = {e["id"]: e for e in json.loads(idx_path.read_text(encoding="utf-8"))}
        except (ValueError, KeyError, TypeError):
            prev = {}
    seen_files: set[str] = set()
    index = []
    stats = {"documents": 0, "changed": [], "added": [], "removed": []}
    used: dict[str, str] = {}
    for doc_id, kind, core_path, snap in rows:
        rel = doc_file(kind, core_path, doc_id)
        if rel in used and used[rel] != doc_id:  # name clash -> disambiguate by id
            rel = rel[:-5] + f".{doc_id[:8].lower()}.json"
        used[rel] = doc_id
        lpath = out / "loro" / f"{doc_id.lower()}.loro"
        pe = prev.get(doc_id.lower())
        if pe and pe.get("file") == rel and pe.get("kind") == kind and pe.get("path") == core_path \
                and lpath.exists() and lpath.stat().st_size == len(snap) \
                and all((out / f).exists() for f in [rel, *pe.get("parts", [])]) and lpath.read_bytes() == snap:
            seen_files.update([rel, *pe.get("parts", [])])
            index.append(pe)
            stats["documents"] += 1
            continue
        doc = loro.LoroDoc()
        doc.import_(snap)
        value = doc.get_deep_value()
        files = {rel: value}
        if kind in PLAYLIST_KINDS:
            skeleton, parts = split_playlists(kind, value)
            files = {rel: skeleton, **parts}
        doc_changed = False
        for frel, fval in files.items():
            text = canonical(fval)
            target = out / frel
            seen_files.add(frel)
            old = target.read_text(encoding="utf-8") if target.exists() else None
            if old != text:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(text, encoding="utf-8", newline="\n")
                (stats["added"] if old is None else stats["changed"]).append(frel)
                doc_changed = True
        if doc_changed or not lpath.exists():  # snapshot-only changes (no JSON change) must not cause a commit
            lpath.write_bytes(snap)
        text = canonical(value)
        entry = {"id": doc_id.lower(), "kind": kind, "path": core_path, "file": rel,
                 "sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()}
        if len(files) > 1:
            entry["parts"] = sorted(f for f in files if f != rel)
        index.append(entry)
        stats["documents"] += 1

    # remove documents that no longer exist in the workspace
    keep_ids = {e["id"] for e in index}
    for f in sorted(out.rglob("*.json")):
        rel = f.relative_to(out).as_posix()
        if rel == "index.json" or rel.startswith("loro/"):
            continue
        if rel not in seen_files:
            f.unlink()
            stats["removed"].append(rel)
    for f in (out / "loro").glob("*.loro"):
        if f.stem not in keep_ids:
            f.unlink()
    for d in sorted((p for p in out.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        if not any(d.iterdir()):
            d.rmdir()

    idx_text = canonical(sorted(index, key=lambda e: e["file"]))
    idx = out / "index.json"
    if not idx.exists() or idx.read_text(encoding="utf-8") != idx_text:
        idx.write_text(idx_text, encoding="utf-8", newline="\n")
    return stats


def active_workspace() -> Path:
    """Find ProPresenter 22's active workspace from its registry (read from a copy)."""
    reg_dir = Path(os.environ["APPDATA"]) / "RenewedVision" / "ProPresenter" / "Workspaces"
    with tempfile.TemporaryDirectory(prefix="pp22reg-") as td:
        for name in ("registry-v1.sqlite3", "registry-v1.sqlite3-wal", "registry-v1.sqlite3-shm"):
            if (reg_dir / name).exists():
                with open(reg_dir / name, "rb") as fi, open(Path(td) / name, "wb") as fo:
                    shutil.copyfileobj(fi, fo)
        con = sqlite3.connect(Path(td) / "registry-v1.sqlite3")
        row = con.execute(
            "select w.root_path from meta m join workspaces w on w.local_uuid = m.value "
            "where m.key = 'active_local_uuid'").fetchone()
        con.close()
    if not row:
        raise SystemExit("active ProPresenter workspace not found in registry")
    return Path(row[0])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workspace", help="ProPresenter 22 workspace folder (default: active one)")
    ap.add_argument("--out", required=True, help="output folder inside the Git repo")
    ap.add_argument("--full", action="store_true", help="decode every document even if unchanged")
    a = ap.parse_args()
    ws = Path(a.workspace) if a.workspace else active_workspace()
    stats = export(ws, Path(a.out), full=a.full)
    stats["workspace"] = ws.name
    print(json.dumps({k: (v if isinstance(v, (int, str)) else {"count": len(v), "files": v[:20]})
                      for k, v in stats.items()}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
