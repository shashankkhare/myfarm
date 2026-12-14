#!/usr/bin/env python3
"""
MyFarm Offline Agronomy Knowledge Base Indexer (SQLite FTS5)

Indexes all Markdown/Text/PDF files under `agronomy_kb/` (including the
pre-bundled India Organic Crop Pack: Basmati Rice, Wheat, Tomato, Mango,
Guava, and NCOF Bio-Formulations) into a fast local SQLite FTS5 database
requiring ~0 MB extra RAM.
"""

from __future__ import annotations

import os
import re
import sqlite3
from pathlib import Path
from typing import Any

DEFAULT_KB_DIR = Path(__file__).resolve().parent / "agronomy_kb"
DEFAULT_DB_PATH = DEFAULT_KB_DIR / ".agronomy_kb.sqlite3"


def _read_text(path: Path) -> str:
    suffix = path.suffix.lower()
    if suffix in (".md", ".txt"):
        return path.read_text(encoding="utf-8", errors="ignore")
    if suffix == ".pdf":
        try:
            from pypdf import PdfReader  # optional dependency

            reader = PdfReader(str(path))
            return "\n".join((p.extract_text() or "") for p in reader.pages)
        except Exception:
            return ""
    return ""


def _split_sections(title: str, text: str) -> list[tuple[str, str]]:
    """Split markdown into logical sections by ## headings for crisp RAG snippets."""
    sections: list[tuple[str, str]] = []
    current_heading = title
    buffer: list[str] = []
    for line in text.splitlines():
        if line.startswith("## ") or line.startswith("### "):
            if buffer:
                sections.append((current_heading, "\n".join(buffer).strip()))
                buffer = []
            current_heading = f"{title} — {line.lstrip('#').strip()}"
        else:
            buffer.append(line)
    if buffer:
        sections.append((current_heading, "\n".join(buffer).strip()))
    return [(h, b) for h, b in sections if b]


def rebuild_index(
    kb_dir: Path = DEFAULT_KB_DIR,
    db_path: Path = DEFAULT_DB_PATH,
) -> int:
    """Rebuild the local SQLite FTS5 index from all crop pack files."""
    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(db_path))
    try:
        conn.execute("DROP TABLE IF EXISTS kb_docs;")
        conn.execute(
            """
            CREATE VIRTUAL TABLE kb_docs USING fts5(
                pack,
                category,
                source_file,
                heading,
                body,
                tokenize='porter unicode61'
            );
            """
        )
        indexed = 0
        for path in sorted(kb_dir.rglob("*")):
            if not path.is_file() or path.name.startswith("."):
                continue
            if path.name.lower() == "readme.md":
                continue
            text = _read_text(path)
            if not text.strip():
                continue
            rel = path.relative_to(kb_dir)
            parts = rel.parts
            pack = parts[0] if len(parts) >= 2 else "custom"
            category = parts[1] if len(parts) >= 3 else "general"
            first_line = next(
                (l.lstrip("#").strip() for l in text.splitlines() if l.strip()),
                path.stem,
            )
            for heading, body in _split_sections(first_line, text):
                conn.execute(
                    "INSERT INTO kb_docs (pack, category, source_file, heading, body) VALUES (?, ?, ?, ?, ?)",
                    (pack, category, str(rel), heading, body),
                )
                indexed += 1
        conn.commit()
        return indexed
    finally:
        conn.close()


def search_kb(
    query: str,
    category: str | None = None,
    limit: int = 5,
    kb_dir: Path = DEFAULT_KB_DIR,
    db_path: Path = DEFAULT_DB_PATH,
) -> list[dict[str, Any]]:
    """Search the offline Agronomy KB using SQLite FTS5 BM25 ranking."""
    if not db_path.exists():
        rebuild_index(kb_dir, db_path)

    tokens = re.findall(r"[a-zA-Z0-9]+", query)
    if not tokens:
        return []
    fts_query = " OR ".join(tokens)

    conn = sqlite3.connect(str(db_path))
    conn.row_factory = sqlite3.Row
    try:
        sql = """
            SELECT pack, category, source_file, heading, body, bm25(kb_docs) AS rank
            FROM kb_docs
            WHERE kb_docs MATCH ?
        """
        params: list[Any] = [fts_query]
        if category:
            sql += " AND category = ?"
            params.append(category)
        sql += " ORDER BY rank LIMIT ?"
        params.append(limit)
        rows = conn.execute(sql, params).fetchall()
        return [
            {
                "pack": r["pack"],
                "category": r["category"],
                "source_file": r["source_file"],
                "heading": r["heading"],
                "body": r["body"],
            }
            for r in rows
        ]
    finally:
        conn.close()


if __name__ == "__main__":
    kb_dir = Path(os.environ.get("MYFARM_KB_DIR", str(DEFAULT_KB_DIR)))
    count = rebuild_index(kb_dir, kb_dir / ".agronomy_kb.sqlite3")
    print(f"Indexed {count} agronomy KB sections from {kb_dir}")
