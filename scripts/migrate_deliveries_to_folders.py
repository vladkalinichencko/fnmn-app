from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import tarfile
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

DEFAULT_CLOUD = Path.home() / "Library/Mobile Documents/com~apple~CloudDocs/REED"
DEFAULT_BACKUP_ROOT = Path.home() / "Library/Application Support/REED"
PACKAGE_NAME = "package.json"


@dataclass
class MigrationStats:
    total_tars: int = 0
    extracted: int = 0
    skipped_existing: int = 0
    superseded_links: int = 0
    superseded_older: int = 0
    assets_written: int = 0
    errors: list[str] = field(default_factory=list)


def item_folder_name(material_id: str) -> str:
    return hashlib.sha256(material_id.encode("utf-8")).hexdigest()


def safe_member_target(folder: Path, member_name: str) -> Path | None:
    rel = Path(member_name)
    if not rel.parts or rel.is_absolute() or ".." in rel.parts:
        return None
    if member_name == "state.json":
        return None
    target = (folder / rel).resolve()
    try:
        target.relative_to(folder.resolve())
    except ValueError:
        return None
    return target


def read_tar_metadata(tar_path: Path) -> tuple[str, str, float] | None:
    mtime = tar_path.stat().st_mtime
    with tarfile.open(tar_path, "r:") as archive:
        member = archive.getmember(PACKAGE_NAME)
        handle = archive.extractfile(member)
        if handle is None:
            return None
        package = json.loads(handle.read())
    material = package.get("material")
    if not isinstance(material, dict):
        return None
    material_id = material.get("id")
    kind = material.get("kind") or "article"
    if not isinstance(material_id, str) or not material_id:
        return None
    return material_id, str(kind), mtime


def choose_winners(tar_paths: list[Path], stats: MigrationStats) -> dict[str, tuple[Path, str, float]]:
    winners: dict[str, tuple[Path, str, float]] = {}
    for tar_path in tar_paths:
        try:
            meta = read_tar_metadata(tar_path)
        except (OSError, ValueError, KeyError, tarfile.TarError) as error:
            stats.errors.append(f"{tar_path.name}: {error}")
            continue
        if meta is None:
            stats.errors.append(f"{tar_path.name}: missing material.id")
            continue
        material_id, kind, mtime = meta
        existing = winners.get(material_id)
        if existing is None:
            winners[material_id] = (tar_path, kind, mtime)
            continue
        _, prev_kind, prev_mtime = existing
        if prev_kind == "link" and kind != "link":
            winners[material_id] = (tar_path, kind, mtime)
            stats.superseded_links += 1
        elif prev_kind != "link" and kind == "link":
            stats.superseded_links += 1
        elif mtime > prev_mtime:
            winners[material_id] = (tar_path, kind, mtime)
            stats.superseded_older += 1
        else:
            stats.superseded_older += 1
    return winners


def extract_tar_to_folder(tar_path: Path, folder: Path, mtime: float, stats: MigrationStats) -> None:
    package_path = folder / PACKAGE_NAME
    if package_path.is_file() and abs(package_path.stat().st_mtime - mtime) < 0.01:
        stats.skipped_existing += 1
        return
    folder.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tar_path, "r:") as archive:
        for member in archive.getmembers():
            if not member.isfile():
                continue
            target = safe_member_target(folder, member.name)
            if target is None:
                continue
            source = archive.extractfile(member)
            if source is None:
                continue
            data = source.read()
            target.parent.mkdir(parents=True, exist_ok=True)
            if member.name == PACKAGE_NAME:
                incoming = target.with_name(f"{target.name}.incoming")
                incoming.write_bytes(data)
                os.utime(incoming, (mtime, mtime))
                incoming.replace(target)
            else:
                if not target.is_file() or target.stat().st_size != len(data):
                    incoming = target.with_name(f"{target.name}.incoming")
                    incoming.write_bytes(data)
                    os.utime(incoming, (mtime, mtime))
                    incoming.replace(target)
                    stats.assets_written += 1
    stats.extracted += 1


def migrate(cloud: Path, backup_root: Path, *, apply: bool) -> MigrationStats:
    deliveries_dir = cloud / "deliveries"
    items_dir = cloud / "items"
    state_dir = cloud / "state"
    stats = MigrationStats()

    if not deliveries_dir.is_dir():
        print(f"No deliveries directory at {deliveries_dir}")
        return stats

    tar_paths = sorted(deliveries_dir.glob("*.tar"))
    stats.total_tars = len(tar_paths)
    winners = choose_winners(tar_paths, stats)
    print(
        f"Scanned {stats.total_tars} tars -> {len(winners)} unique items "
        f"(superseded_links={stats.superseded_links}, superseded_older={stats.superseded_older}, "
        f"errors={len(stats.errors)})"
    )
    if not apply:
        return stats

    if stats.errors:
        print("Aborting live apply due to read errors:")
        for line in stats.errors[:20]:
            print(f"  {line}")
        return stats

    items_dir.mkdir(parents=True, exist_ok=True)
    for index, (material_id, (tar_path, _, mtime)) in enumerate(sorted(winners.items()), start=1):
        folder = items_dir / item_folder_name(material_id)
        try:
            extract_tar_to_folder(tar_path, folder, mtime, stats)
        except (OSError, ValueError, tarfile.TarError) as error:
            stats.errors.append(f"{material_id} ({tar_path.name}): {error}")
        if index % 250 == 0 or index == len(winners):
            print(
                f"Progress {index}/{len(winners)}: extracted={stats.extracted} "
                f"skipped={stats.skipped_existing} assets={stats.assets_written} errors={len(stats.errors)}",
                flush=True,
            )

    if stats.errors:
        print("Errors during extraction; leaving deliveries/ and state/ in place:")
        for line in stats.errors[:20]:
            print(f"  {line}")
        return stats

    for material_id in winners:
        package_path = items_dir / item_folder_name(material_id) / PACKAGE_NAME
        if not package_path.is_file():
            stats.errors.append(f"missing after extract: {material_id}")
    if stats.errors:
        print("Verification failed; leaving deliveries/ and state/ in place.")
        return stats

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    backup_dir = backup_root / f"backup-folder-migration-{stamp}"
    backup_dir.mkdir(parents=True, exist_ok=True)
    shutil.move(str(deliveries_dir), str(backup_dir / "deliveries"))
    print(f"Moved deliveries/ -> {backup_dir / 'deliveries'}")
    if state_dir.is_dir():
        shutil.move(str(state_dir), str(backup_dir / "state"))
        print(f"Moved state/ -> {backup_dir / 'state'}")
    return stats


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--cloud", type=Path, default=DEFAULT_CLOUD)
    parser.add_argument("--backup-root", type=Path, default=DEFAULT_BACKUP_ROOT)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    migrate(args.cloud, args.backup_root, apply=args.apply)


if __name__ == "__main__":
    main()
