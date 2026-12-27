import os
import zipfile
from pathlib import Path

import pytest

from minimemory.research import WebResearch, _public_http_url
from minimemory.workspace import (
    apply_file, bundle_project, inspect_project, read_project_file,
)


def test_research_empty_query_rejected():
    with pytest.raises(ValueError):
        WebResearch().search("   ")


def test_localhost_fetch_rejected_before_network():
    with pytest.raises(ValueError):
        _public_http_url("http://localhost/private")


def test_project_inspection_and_read(tmp_path):
    (tmp_path / "main.py").write_text("print('ok')", encoding="utf-8")
    (tmp_path / ".env").write_text("SECRET=x", encoding="utf-8")
    (tmp_path / "node_modules").mkdir()
    (tmp_path / "node_modules" / "hidden.js").write_text("x", encoding="utf-8")
    report = inspect_project(tmp_path)
    assert report["file_count"] == 1
    assert read_project_file(tmp_path, "main.py") == "print('ok')"
    with pytest.raises(ValueError):
        read_project_file(tmp_path, "../outside.txt")
    with pytest.raises(ValueError):
        read_project_file(tmp_path, ".env")


def test_project_apply_requires_approval_and_makes_backup(tmp_path):
    target = tmp_path / "app.py"
    target.write_text("old", encoding="utf-8")
    with pytest.raises(PermissionError):
        apply_file(tmp_path, "app.py", "new")
    result = apply_file(tmp_path, "app.py", "new", approved=True)
    assert target.read_text(encoding="utf-8") == "new"
    assert result["backup"]
    assert Path(result["backup"]).read_text(encoding="utf-8") == "old"


def test_zip_excludes_secrets_and_generated_folders(tmp_path):
    (tmp_path / "src").mkdir()
    (tmp_path / "src" / "main.py").write_text("pass", encoding="utf-8")
    (tmp_path / ".env.local").write_text("SECRET=x", encoding="utf-8")
    (tmp_path / ".venv").mkdir()
    (tmp_path / ".venv" / "secret.py").write_text("x", encoding="utf-8")
    archive = tmp_path.parent / (tmp_path.name + "-source.zip")
    bundle_project(tmp_path, archive)
    with zipfile.ZipFile(archive) as z:
        names = z.namelist()
    assert names == ["src/main.py"]


def test_zip_cannot_be_created_inside_project(tmp_path):
    with pytest.raises(ValueError):
        bundle_project(tmp_path, tmp_path / "out.zip")
