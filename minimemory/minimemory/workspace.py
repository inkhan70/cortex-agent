"""Conservative project inspection, approved file updates and source bundling."""
from __future__ import annotations

import difflib
import os
import shutil
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, Iterable, List

EXCLUDED_DIRS = {".git", ".hg", ".svn", ".venv", "venv", "node_modules", "__pycache__", ".dart_tool", "build", "dist", "target", ".idea", ".vscode", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".next", ".gradle", "Pods", "DerivedData", "coverage", "htmlcov"}
SECRET_NAMES = {".env", ".env.local", ".env.production", "id_rsa", "id_ed25519", "credentials.json", "secrets.json", "key.properties", ".npmrc", ".pypirc", ".netrc", ".git-credentials", ".ds_store"}
SECRET_SUFFIXES = {".pem", ".p12", ".pfx", ".jks", ".keystore"}
MAX_FILE_BYTES = 2_000_000


def _safe_root(root: str | Path) -> Path:
    path = Path(root).expanduser().resolve(strict=True)
    if not path.is_dir():
        raise ValueError("Project path must be a directory")
    return path


def _safe_relative(root: Path, relative: str) -> Path:
    raw = root / relative
    # Reject symlinks in every existing path component before resolving.
    cursor = root
    for part in Path(relative).parts:
        if part in ("..", ""):
            raise ValueError("Invalid project-relative path")
        cursor = cursor / part
        if cursor.is_symlink():
            raise ValueError("Symlinks are not eligible for project edits")
    candidate = raw.resolve()
    try:
        candidate.relative_to(root)
    except ValueError as exc:
        raise ValueError("Path escapes the selected project") from exc
    return candidate


def is_excluded(path: Path) -> bool:
    if any(part in EXCLUDED_DIRS for part in path.parts):
        return True
    name = path.name.lower()
    sensitive_name = any(token in name for token in ("service-account", "private-key", "credentials", "secret"))
    return name in SECRET_NAMES or name.startswith(".env.") or sensitive_name or name.endswith(".env") or path.suffix.lower() in SECRET_SUFFIXES or path.suffix.lower() == ".mobileprovision"


def inspect_project(root: str | Path, max_files: int = 5000) -> Dict:
    base = _safe_root(root)
    files, languages, total = [], {}, 0
    for current, dirs, names in os.walk(base, followlinks=False):
        dirs[:] = [d for d in dirs if d not in EXCLUDED_DIRS and not (Path(current) / d).is_symlink()]
        for name in names:
            path = Path(current) / name
            rel = path.relative_to(base)
            if is_excluded(rel) or path.is_symlink():
                continue
            try:
                size = path.stat().st_size
            except OSError:
                continue
            files.append({"path": rel.as_posix(), "size": size})
            total += size
            ext = path.suffix.lower() or "[no extension]"
            languages[ext] = languages.get(ext, 0) + 1
            if len(files) >= max_files:
                break
        if len(files) >= max_files:
            break
    markers = {"pyproject.toml": "Python", "pubspec.yaml": "Flutter/Dart", "package.json": "Node.js", "Cargo.toml": "Rust", "go.mod": "Go", "pom.xml": "Java/Maven", "build.gradle": "Gradle"}
    detected = [kind for marker, kind in markers.items() if (base / marker).exists()]
    return {"root": str(base), "files": files, "file_count": len(files), "total_bytes": total, "extensions": languages, "project_types": detected, "truncated": len(files) >= max_files}


def read_project_file(root: str | Path, relative: str, max_bytes: int = MAX_FILE_BYTES) -> str:
    base = _safe_root(root)
    path = _safe_relative(base, relative)
    if is_excluded(Path(relative)) or not path.is_file() or path.is_symlink():
        raise ValueError("File is not eligible for project reading")
    if path.stat().st_size > max_bytes:
        raise ValueError("File exceeds the configured read limit")
    raw = path.read_bytes()
    if b"\x00" in raw[:8192]:
        raise ValueError("Binary files cannot be read as source text")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError("File is not valid UTF-8 source text") from exc


def apply_file(root: str | Path, relative: str, content: str, approved: bool = False) -> Dict:
    if not approved:
        raise PermissionError("File updates require explicit --approve confirmation")
    base = _safe_root(root)
    path = _safe_relative(base, relative)
    if is_excluded(Path(relative)) or path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError("Target file is not eligible for update")
    if len(content.encode("utf-8")) > MAX_FILE_BYTES:
        raise ValueError("Updated file exceeds the configured size limit")
    if path.exists() and path.is_file():
        existing = path.read_bytes()
        if b"\x00" in existing[:8192]:
            raise ValueError("Binary files cannot be overwritten by the text editor")
    path.parent.mkdir(parents=True, exist_ok=True)
    backup = None
    if path.exists():
        stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        backup = path.with_name(path.name + ".cortex-backup-" + stamp)
        shutil.copy2(path, backup)
    temp = path.with_name(path.name + ".cortex-tmp")
    temp.write_text(content, encoding="utf-8")
    os.replace(temp, path)
    return {"updated": str(path), "backup": str(backup) if backup else None}


def bundle_project(root: str | Path, output: str | Path) -> Dict:
    base = _safe_root(root)
    out = Path(output).expanduser().resolve()
    if out == base or base in out.parents:
        raise ValueError("ZIP output must be outside the project directory")
    out.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
        for current, dirs, names in os.walk(base, followlinks=False):
            dirs[:] = [d for d in dirs if d not in EXCLUDED_DIRS and not (Path(current) / d).is_symlink()]
            for name in names:
                path = Path(current) / name
                rel = path.relative_to(base)
                if is_excluded(rel) or path.is_symlink() or not path.is_file():
                    continue
                if path.stat().st_size > 50_000_000:
                    continue
                archive.write(path, rel.as_posix())
                count += 1
    return {"archive": str(out), "files": count, "bytes": out.stat().st_size}


def preview_diff(old: str, new: str, filename: str = "file") -> str:
    return "".join(difflib.unified_diff(old.splitlines(True), new.splitlines(True), fromfile=filename, tofile=filename + " (proposed)"))
