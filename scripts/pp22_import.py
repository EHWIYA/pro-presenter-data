"""GitHub (pp22 branch) -> this PC's ProPresenter 22 workspace.

Run only while ProPresenter is closed. For every document another PC changed
since the common Git base, the other PC's Loro snapshot is merged into the
local document (Loro CRDT merge, so edits from both sides are kept).

Three-way rules (base = merge-base of local HEAD and the remote commit):
  * remote changed, local row exists      -> CRDT merge into local row
  * remote added/changed, local row absent -> insert remote document
  * remote deleted, local unchanged since base -> delete local row
  * remote deleted, local changed since base   -> keep local (edit wins)
  * remote renamed/moved, local path == base   -> apply new path
  * two different documents end up with the same name (made separately on two PCs)
      -> the one changed most recently wins (Git commit time of each document); the
         other is removed here, or not taken in. The DB backup still has it.

Local edits must already be exported and committed (pp22-sync does that first),
so HEAD always describes the local database.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sqlite3
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import loro

DB = "workspace-v1.sqlite3"


def path_key(path: str | None) -> str | None:
    """ProPresenter keeps a lower-case copy of every name (core_path_key) and refuses to
    open the workspace when a row's key is not lower(core_path): "invalid core_path_key"."""
    return path.lower() if path else path


def repair_keys(con, stats: dict) -> None:
    """Fix rows an older importer wrote with core_path_key = core_path (upper-case letters)."""
    for doc_id, path, key in con.execute(
            "select document_id, core_path, core_path_key from workspace_streams "
            "where core_path is not null").fetchall():
        if key != path_key(path):
            con.execute("update workspace_streams set core_path_key=? where document_id=? and core_path=?",
                        (path_key(path), doc_id, path))
            stats["keys_fixed"].append(path)


def _varint(x: int) -> bytes:
    out = bytearray()
    while True:
        b = x & 0x7F
        x >>= 7
        if x:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def _read_varint(b: bytes, i: int) -> tuple[int, int]:
    x = s = 0
    while True:
        c = b[i]
        i += 1
        x |= (c & 0x7F) << s
        s += 7
        if c < 0x80:
            return x, i


def pp_version_vector(doc: "loro.LoroDoc") -> bytes:
    """Version vector bytes exactly as ProPresenter writes them (peers sorted ascending).
    loro encodes the same map in hash order; verified byte-identical on all 469 rows."""
    raw = doc.oplog_vv.encode()
    n, i = _read_varint(raw, 0)
    m = {}
    for _ in range(n):
        p, i = _read_varint(raw, i)
        c, i = _read_varint(raw, i)
        m[p] = c
    return _varint(len(m)) + b"".join(_varint(p) + _varint(c) for p, c in sorted(m.items()))


def git(repo: Path, *args: str, binary: bool = False):
    r = subprocess.run(["git", "-C", str(repo), *args], capture_output=True)
    if r.returncode:
        raise SystemExit(f"git {' '.join(args)} failed: {r.stderr.decode('utf-8', 'replace')}")
    return r.stdout if binary else r.stdout.decode("utf-8")


def show(repo: Path, rev: str, path: str) -> bytes | None:
    r = subprocess.run(["git", "-C", str(repo), "show", f"{rev}:{path}"], capture_output=True)
    return r.stdout if r.returncode == 0 else None


def index_at(repo: Path, rev: str) -> dict[str, dict]:
    raw = show(repo, rev, "workspace/index.json")
    return {e["id"]: e for e in json.loads(raw)} if raw else {}


def doc_time(repo: Path, rev: str, doc_id: str) -> int:
    """Last commit time (ms) touching this document at rev; 0 if never committed."""
    r = subprocess.run(["git", "-C", str(repo), "log", "-1", "--format=%ct", rev, "--",
                        f"workspace/loro/{doc_id}.loro"], capture_output=True)
    out = r.stdout.decode().strip() if r.returncode == 0 else ""
    return int(out) * 1000 if out else 0


def name_clash(con, repo: Path, remote: str, doc_id: str, kind: str, path: str | None, stats: dict, label: str) -> bool:
    """Another local document already uses this name: newer one wins.
    Returns True when the remote document may take the name."""
    if not path:
        return True
    row = con.execute("select document_id, updated_at_ms from workspace_streams "
                      "where scope = 0 and kind = ? and core_path_key = ? and document_id != ?",
                      (kind, path_key(path), bytes.fromhex(doc_id))).fetchone()
    if row is None:
        return True
    local_id = row[0].hex()
    local_t = doc_time(repo, "HEAD", local_id) or (row[1] or 0)
    remote_t = doc_time(repo, remote, doc_id)
    if remote_t > local_t:
        con.execute("delete from workspace_streams where document_id = ? and scope = 0", (row[0],))
        stats["replaced"].append(f"{label} (다른 PC 것이 더 최근)")
        return True
    stats["kept"].append(f"{label} (이 PC 것이 더 최근)")
    return False


def changed_ids(repo: Path, base: str, remote: str) -> set[str]:
    out = git(repo, "diff", "--name-only", "--no-renames", base, remote, "--", "workspace/loro")
    return {Path(p).stem for p in out.split() if p.endswith(".loro")}


def backup(store: Path, keep_dir: Path, keep: int = 5) -> Path:
    dst = keep_dir / datetime.now().strftime("%Y%m%d-%H%M%S")
    dst.mkdir(parents=True, exist_ok=True)
    for f in store.glob(DB + "*"):
        shutil.copy2(f, dst / f.name)
    olds = sorted(p for p in keep_dir.iterdir() if p.is_dir())
    for p in olds[:-keep]:
        shutil.rmtree(p, ignore_errors=True)
    return dst


def run(workspace: Path, repo: Path, base: str, remote: str, backup_dir: Path | None, dry: bool) -> dict:
    store = workspace / "DocumentStore"
    if not (store / DB).exists():
        raise SystemExit(f"workspace database not found: {store}")
    base_idx, head_idx, remote_idx = index_at(repo, base), index_at(repo, "HEAD"), index_at(repo, remote)
    ids = changed_ids(repo, base, remote)
    # ids that vanished from the remote index (deleted there)
    ids |= {i for i in base_idx if i not in remote_idx}
    stats = {"merged": [], "inserted": [], "deleted": [], "moved": [], "kept": [], "replaced": [], "keys_fixed": [], "unchanged": 0}
    if not ids:
        with sqlite3.connect(store / DB, timeout=30) as probe:
            bad = [r for r in probe.execute("select core_path, core_path_key from workspace_streams "
                                            "where core_path is not null") if r[1] != path_key(r[0])]
        if not bad:
            return stats
    if backup_dir and not dry:
        stats["backup"] = str(backup(store, backup_dir))

    con = sqlite3.connect(store / DB, timeout=30)
    con.execute("PRAGMA busy_timeout=30000")
    now = int(time.time() * 1000)
    try:
        con.execute("BEGIN IMMEDIATE")
        repair_keys(con, stats)
        # deletions first, so a name freed on the other PC is free here before inserts
        for doc_id in sorted(ids, key=lambda i: (i in remote_idx, i)):
            blob_id = bytes.fromhex(doc_id)
            row = con.execute(
                "select snapshot, version_vector, core_path from workspace_streams "
                "where document_id = ? and scope = 0", (blob_id,)).fetchone()
            r_entry, b_entry = remote_idx.get(doc_id), base_idx.get(doc_id)
            name = (r_entry or b_entry or {}).get("path") or (r_entry or b_entry or {}).get("kind")

            if r_entry is None:  # deleted on the other PC
                if row is None:
                    continue
                head_loro = show(repo, "HEAD", f"workspace/loro/{doc_id}.loro")
                base_loro = show(repo, base, f"workspace/loro/{doc_id}.loro")
                if head_loro == base_loro:
                    con.execute("delete from workspace_streams where document_id = ? and scope = 0", (blob_id,))
                    stats["deleted"].append(name)
                else:
                    stats["kept"].append(name)
                continue

            remote_loro = show(repo, remote, f"workspace/loro/{doc_id}.loro")
            if remote_loro is None:
                continue
            doc = loro.LoroDoc()
            if row is not None:
                doc.import_(row[0])
                before = pp_version_vector(doc)
                doc.import_(remote_loro)
                after = pp_version_vector(doc)
                if after != before:
                    snap = doc.export(loro.ExportMode.Snapshot())
                    con.execute(
                        "update workspace_streams set snapshot=?, version_vector=?, sha256=?, byte_count=?, "
                        "updated_at_ms=? where document_id=? and scope=0",
                        (snap, after, hashlib.sha256(snap).digest(), len(snap), now, blob_id))
                    stats["merged"].append(name)
                else:
                    stats["unchanged"] += 1
                # path change (rename / move to another library)
                r_path, b_path, l_path = r_entry.get("path"), (b_entry or {}).get("path"), row[2]
                if r_path and r_path != l_path and l_path == b_path and \
                        name_clash(con, repo, remote, doc_id, r_entry["kind"], r_path, stats, r_path):
                    con.execute("update workspace_streams set core_path=?, core_path_key=? "
                                "where document_id=? and scope=0", (r_path, path_key(r_path), blob_id))
                    stats["moved"].append(f"{l_path} -> {r_path}")
            else:
                path = r_entry.get("path")
                if not name_clash(con, repo, remote, doc_id, r_entry["kind"], path, stats, name):
                    continue
                doc.import_(remote_loro)
                snap = doc.export(loro.ExportMode.Snapshot())
                con.execute(
                    "insert into workspace_streams (document_id, scope, location_type, kind, core_path, availability, "
                    "snapshot, version_vector, sha256, byte_count, updated_at_ms, last_shared_version_vector, "
                    "last_shared_version_vector_absence_reason, core_path_key) "
                    "values (?, 0, ?, ?, ?, 0, ?, ?, ?, ?, ?, NULL, 2, ?)",
                    (blob_id, 1 if path else 0, r_entry["kind"], path, snap, pp_version_vector(doc),
                     hashlib.sha256(snap).digest(), len(snap), now, path_key(path)))
                stats["inserted"].append(name)
        if dry:
            con.execute("ROLLBACK")
        else:
            con.execute("COMMIT")
            con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    except BaseException:
        con.execute("ROLLBACK")
        raise
    finally:
        con.close()
    return stats


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--workspace", help="ProPresenter 22 workspace folder (default: active one)")
    ap.add_argument("--repo", required=True)
    ap.add_argument("--remote", default="origin/pp22")
    ap.add_argument("--base", help="common base commit (default: merge-base HEAD remote)")
    ap.add_argument("--backup-dir")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    repo = Path(a.repo)
    if a.workspace:
        ws = Path(a.workspace)
    else:
        sys.path.insert(0, str(Path(__file__).parent))
        from pp22_export import active_workspace
        ws = active_workspace()
    base = a.base or git(repo, "merge-base", "HEAD", a.remote).strip()
    stats = run(ws, repo, base, a.remote, Path(a.backup_dir) if a.backup_dir else None, a.dry_run)
    print(json.dumps({k: (v if isinstance(v, (int, str)) else {"count": len(v), "items": v[:20]})
                      for k, v in stats.items()}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
