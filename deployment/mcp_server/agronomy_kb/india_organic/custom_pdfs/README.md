# Custom Farm PDFs & Local KVK Guides

Drop any district KVK, ICAR, or organic certifier `.pdf` or `.md` guides into this folder, then run:

```bash
python /opt/myfarm/mcp_server/kb_index.py
```

They will be indexed offline into SQLite FTS5 and immediately searchable by Ollama bots via `search_agronomy_kb()`.
