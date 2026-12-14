# MyFarm Local MCP Server & Ollama Bot Runner

Runs **100% offline on the Farm LAN** alongside Couchbase Sync Gateway and Ollama.

## Setup (One-Time)
```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# Pull a local tool-calling model in Ollama
ollama pull qwen2.5:7b
```

## 1. Run as an MCP Server (for Google ADK, LangGraph, Open WebUI, n8n, etc.)
```bash
export MYFARM_SG_URL="http://127.0.0.1:4984/myfarm"
export MYFARM_SG_USER="myfarm_sync"
export MYFARM_SG_PASS="myfarm_sync_pass"
python myfarm_mcp_server.py
```

## 2. Run the Automatic Ollama Bot Runner
Automatically executes every English `BotDefinition` created in **MyFarm → Settings → Create Bot (English)**:
```bash
export OLLAMA_URL="http://127.0.0.1:11434"
export OLLAMA_MODEL="qwen2.5:7b"
python ollama_bot_runner.py
```
