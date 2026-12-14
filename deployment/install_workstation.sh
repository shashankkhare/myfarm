#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# MyFarm Turnkey Farm Workstation Installer (100% Offline After Setup)
#
# Automatically installs, configures, and enables on boot:
#   1. Couchbase Server Community + Sync Gateway (bound to Farm LAN :4984)
#   2. Mosquitto MQTT Broker (bound to Farm LAN :1883 for ESP32 sensors/valves)
#   3. Ollama + local tool-calling LLM (default: qwen2.5:7b)
#   4. MyFarm MCP Server + Ollama Bot Runner (systemd service)
#   5. MyFarm Linux Workstation Desktop Entry
#
# Idempotent: safe to re-run without deleting existing farm data.
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_ROOT="/opt/myfarm"

CB_VERSION="${CB_VERSION:-7.6.2}"
SGW_VERSION="${SGW_VERSION:-3.2.1}"
CB_USER="${CB_USER:-Administrator}"
CB_PASS="${CB_PASS:-myfarm_admin_pass}"
BUCKET_NAME="${BUCKET_NAME:-myfarm}"
RBAC_USER="${RBAC_USER:-myfarm_sync}"
RBAC_PASS="${RBAC_PASS:-myfarm_sync_pass}"
OLLAMA_MODEL="${OLLAMA_MODEL:-qwen2.5:7b}"
SGW_CONFIG="/opt/sync_gateway/sync_gateway.json"

if [[ $EUID -ne 0 ]]; then
  echo "Re-running with sudo..."
  exec sudo -E bash "$0" "$@"
fi

echo "====================================================================="
echo "  MyFarm Turnkey Workstation Setup"
echo "====================================================================="

# -----------------------------------------------------------------------------
# 1. Base System Dependencies & Mosquitto MQTT Broker
# -----------------------------------------------------------------------------
echo "[1/5] Installing base tools & Mosquitto MQTT broker..."
apt-get update -qq
apt-get install -y -qq curl wget jq python3 python3-venv python3-pip mosquitto mosquitto-clients

cat <<'EOF' > /etc/mosquitto/conf.d/myfarm.conf
# MyFarm Farm LAN MQTT Broker (ESP32 sensors & valves)
listener 1883 0.0.0.0
allow_anonymous true
persistence true
persistence_location /var/lib/mosquitto/
EOF

systemctl enable mosquitto
systemctl restart mosquitto
echo "  -> Mosquitto running on 0.0.0.0:1883"

# -----------------------------------------------------------------------------
# 2. Couchbase Server + Sync Gateway (Idempotent)
# -----------------------------------------------------------------------------
echo "[2/5] Setting up Couchbase Server ${CB_VERSION} & Sync Gateway ${SGW_VERSION}..."
mkdir -p "${INSTALL_ROOT}/cache"

if ! dpkg -s couchbase-server-community >/dev/null 2>&1; then
  CB_DEB="${INSTALL_ROOT}/cache/couchbase-server-community_${CB_VERSION}-linux_amd64.deb"
  if [[ ! -f "${CB_DEB}" ]]; then
    wget -q --show-progress -O "${CB_DEB}" \
      "https://packages.couchbase.com/releases/${CB_VERSION}/couchbase-server-community_${CB_VERSION}-linux_amd64.deb"
  fi
  dpkg -i "${CB_DEB}" || apt-get install -f -y -qq
fi

systemctl enable couchbase-server
systemctl start couchbase-server

echo "  -> Waiting for Couchbase Server REST API (:8091)..."
for _ in $(seq 1 45); do
  if curl -sf http://127.0.0.1:8091/pools >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

# Initialize cluster only if not already initialized
if ! curl -sf -u "${CB_USER}:${CB_PASS}" http://127.0.0.1:8091/pools/default >/dev/null 2>&1; then
  echo "  -> Initializing Couchbase cluster & bucket '${BUCKET_NAME}'..."
  curl -sf -X POST http://127.0.0.1:8091/settings/web \
    -d "username=${CB_USER}&password=${CB_PASS}&port=SAME" >/dev/null
  curl -sf -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/node/controller/setupServices \
    -d "services=kv,index,n1ql" >/dev/null
  curl -sf -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/pools/default \
    -d "memoryQuota=512" -d "indexMemoryQuota=256" >/dev/null
fi

if ! curl -sf -u "${CB_USER}:${CB_PASS}" "http://127.0.0.1:8091/pools/default/buckets/${BUCKET_NAME}" >/dev/null 2>&1; then
  curl -sf -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/pools/default/buckets \
    -d "name=${BUCKET_NAME}" -d "ramQuotaMB=256" -d "bucketType=couchbase" >/dev/null
  sleep 5
fi

curl -sf -u "${CB_USER}:${CB_PASS}" -X PUT "http://127.0.0.1:8091/settings/rbac/users/local/${RBAC_USER}" \
  -d "name=${RBAC_USER}&password=${RBAC_PASS}&roles=admin" >/dev/null || true

if ! dpkg -s couchbase-sync-gateway-community >/dev/null 2>&1; then
  SGW_DEB="${INSTALL_ROOT}/cache/couchbase-sync-gateway-community_${SGW_VERSION}_x86_64.deb"
  if [[ ! -f "${SGW_DEB}" ]]; then
    wget -q --show-progress -O "${SGW_DEB}" \
      "https://packages.couchbase.com/releases/couchbase-sync-gateway/${SGW_VERSION}/couchbase-sync-gateway-community_${SGW_VERSION}_x86_64.deb"
  fi
  dpkg -i "${SGW_DEB}" || apt-get install -f -y -qq
fi

mkdir -p /opt/sync_gateway
cat <<EOF > "${SGW_CONFIG}"
{
  "interface": "0.0.0.0:4984",
  "adminInterface": "127.0.0.1:4985",
  "logging": {
    "console": { "log_keys": ["*"], "log_level": "info" }
  },
  "databases": {
    "${BUCKET_NAME}": {
      "server": "http://127.0.0.1:8091",
      "bucket": "${BUCKET_NAME}",
      "username": "${RBAC_USER}",
      "password": "${RBAC_PASS}",
      "enable_shared_bucket_access": true,
      "import_docs": true,
      "users": {
        "${RBAC_USER}": {
          "password": "${RBAC_PASS}",
          "admin_channels": ["*"]
        }
      },
      "sync": $(jq -Rs . < "${SCRIPT_DIR}/sync_function.js")
    }
  }
}
EOF

cat <<EOF > /etc/systemd/system/myfarm-sync-gateway.service
[Unit]
Description=MyFarm Couchbase Sync Gateway (Farm LAN)
After=network.target couchbase-server.service
Requires=couchbase-server.service

[Service]
Type=simple
ExecStart=/opt/couchbase-sync-gateway/bin/sync_gateway ${SGW_CONFIG}
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable myfarm-sync-gateway
systemctl restart myfarm-sync-gateway
echo "  -> Sync Gateway running on 0.0.0.0:4984/${BUCKET_NAME}"

# -----------------------------------------------------------------------------
# 3. Ollama + Offline Tool-Calling Model
# -----------------------------------------------------------------------------
echo "[3/5] Installing Ollama & pulling local model (${OLLAMA_MODEL})..."
if ! command -v ollama >/dev/null 2>&1; then
  curl -fsSL https://ollama.com/install.sh | sh
fi
systemctl enable ollama || true
systemctl start ollama || true

for _ in $(seq 1 20); do
  if curl -sf http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
    break
  fi
  sleep 2
done

if ! ollama list 2>/dev/null | grep -q "${OLLAMA_MODEL}"; then
  ollama pull "${OLLAMA_MODEL}"
fi
echo "  -> Ollama ready with ${OLLAMA_MODEL}"

# -----------------------------------------------------------------------------
# 4. MyFarm MCP Server & Ollama Bot Runner (systemd)
# -----------------------------------------------------------------------------
echo "[4/5] Installing MyFarm MCP Server & Ollama Bot Runner..."
mkdir -p "${INSTALL_ROOT}/mcp_server"
cp -r "${SCRIPT_DIR}/mcp_server/"* "${INSTALL_ROOT}/mcp_server/"

if [[ ! -d "${INSTALL_ROOT}/mcp_server/.venv" ]]; then
  python3 -m venv "${INSTALL_ROOT}/mcp_server/.venv"
fi
"${INSTALL_ROOT}/mcp_server/.venv/bin/pip" install -q --upgrade pip
"${INSTALL_ROOT}/mcp_server/.venv/bin/pip" install -q -r "${INSTALL_ROOT}/mcp_server/requirements.txt"
"${INSTALL_ROOT}/mcp_server/.venv/bin/python" "${INSTALL_ROOT}/mcp_server/kb_index.py"

cat <<EOF > /etc/systemd/system/myfarm-bot-runner.service
[Unit]
Description=MyFarm Offline Ollama + MCP Bot Runner
After=network.target myfarm-sync-gateway.service ollama.service mosquitto.service

[Service]
Type=simple
WorkingDirectory=${INSTALL_ROOT}/mcp_server
Environment=MYFARM_SG_URL=http://127.0.0.1:4984/${BUCKET_NAME}
Environment=MYFARM_SG_USER=${RBAC_USER}
Environment=MYFARM_SG_PASS=${RBAC_PASS}
Environment=OLLAMA_URL=http://127.0.0.1:11434
Environment=OLLAMA_MODEL=${OLLAMA_MODEL}
ExecStart=${INSTALL_ROOT}/mcp_server/.venv/bin/python ${INSTALL_ROOT}/mcp_server/ollama_bot_runner.py
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable myfarm-bot-runner
systemctl restart myfarm-bot-runner
echo "  -> MyFarm Ollama MCP Bot Runner active"

# Install & enable USB Mesh Gateway <-> Mosquitto Bridge service
mkdir -p "${INSTALL_ROOT}/esp32_mesh"
cp -r "${SCRIPT_DIR}/esp32_mesh/"* "${INSTALL_ROOT}/esp32_mesh/"

cat <<EOF > /etc/systemd/system/myfarm-mesh-gateway.service
[Unit]
Description=MyFarm USB ESP32 Mesh Gateway Bridge (Serial <-> Mosquitto)
After=network.target mosquitto.service

[Service]
Type=simple
WorkingDirectory=${INSTALL_ROOT}/esp32_mesh
Environment=MYFARM_MQTT_HOST=127.0.0.1
Environment=MYFARM_MQTT_PORT=1883
ExecStart=${INSTALL_ROOT}/mcp_server/.venv/bin/python ${INSTALL_ROOT}/esp32_mesh/serial_mqtt_bridge.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable myfarm-mesh-gateway
systemctl restart myfarm-mesh-gateway
echo "  -> MyFarm USB Mesh Gateway Bridge active"

# -----------------------------------------------------------------------------
# 5. Health Summary
# -----------------------------------------------------------------------------
echo "[5/5] Verifying MyFarm Workstation Services..."
LAN_IP="$(hostname -I | awk '{print $1}')"

for svc in couchbase-server myfarm-sync-gateway mosquitto ollama myfarm-bot-runner myfarm-mesh-gateway; do
  STATUS="$(systemctl is-active "${svc}" 2>/dev/null || echo inactive)"
  printf "  %-24s : %s\n" "${svc}" "${STATUS}"
done

echo ""
echo "====================================================================="
echo "  MyFarm Workstation is READY (100% Offline Farm LAN)!"
echo "  Sync Gateway URL : ws://${LAN_IP}:4984/${BUCKET_NAME}"
echo "  MQTT Broker      : mqtt://${LAN_IP}:1883"
echo "  Ollama API       : http://127.0.0.1:11434 (${OLLAMA_MODEL})"
echo "  MCP Server       : ${INSTALL_ROOT}/mcp_server/myfarm_mcp_server.py"
echo "====================================================================="
