#!/bin/bash
set -e

# =============================================================================
# MyFarm On-Farm Central Database Setup (Couchbase Server + Sync Gateway)
# Runs inside the farm's local network — zero internet dependence at runtime.
# =============================================================================

ENV="development" # Change to "production" once live to protect farm data

CB_VERSION="7.6.2"
SGW_VERSION="3.2.1"
CB_USER="Administrator"
CB_PASS="myfarm_admin_pass"
BUCKET_NAME="myfarm"
RBAC_USER="myfarm_sync"
RBAC_PASS="myfarm_sync_pass"
SGW_CONFIG="/opt/sync_gateway/sync_gateway.json"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "Checking environment..."
if [ "$ENV" == "production" ]; then
  echo "Error: Script is in production mode. Aborting to prevent data loss."
  exit 1
fi

echo "DEV MODE: Cleaning up previous Couchbase installations..."
sudo systemctl stop couchbase-server &> /dev/null || true
sudo systemctl stop sync_gateway &> /dev/null || true
sudo dpkg --purge couchbase-server-community &> /dev/null || true
sudo dpkg --purge couchbase-sync-gateway-community &> /dev/null || true
sudo rm -rf /opt/couchbase /opt/sync_gateway

echo "Installing Couchbase Server ${CB_VERSION}..."
if [ ! -f "couchbase-server-community_${CB_VERSION}-linux_amd64.deb" ]; then
  wget "https://packages.couchbase.com/releases/${CB_VERSION}/couchbase-server-community_${CB_VERSION}-linux_amd64.deb"
fi
sudo dpkg -i "couchbase-server-community_${CB_VERSION}-linux_amd64.deb"
sudo systemctl enable couchbase-server
sudo systemctl start couchbase-server

echo "Waiting for Couchbase Server to initialize..."
sleep 40

echo "Configuring Couchbase cluster..."
curl -s -X POST http://127.0.0.1:8091/settings/web \
  -d "username=${CB_USER}&password=${CB_PASS}&port=SAME"

curl -s -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/node/controller/setupServices \
  -d "services=kv,index,n1ql"

curl -s -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/pools/default \
  -d "memoryQuota=512" -d "indexMemoryQuota=256"

echo "Creating bucket '${BUCKET_NAME}'..."
curl -s -u "${CB_USER}:${CB_PASS}" -X POST http://127.0.0.1:8091/pools/default/buckets \
  -d "name=${BUCKET_NAME}" -d "ramQuotaMB=256" -d "bucketType=couchbase"

sleep 5

echo "Creating RBAC user '${RBAC_USER}'..."
curl -s -u "${CB_USER}:${CB_PASS}" -X PUT "http://127.0.0.1:8091/settings/rbac/users/local/${RBAC_USER}" \
  -d "name=${RBAC_USER}&password=${RBAC_PASS}&roles=admin"

echo "Installing Couchbase Sync Gateway ${SGW_VERSION}..."
if [ ! -f "couchbase-sync-gateway-community_${SGW_VERSION}_x86_64.deb" ]; then
  wget "https://packages.couchbase.com/releases/couchbase-sync-gateway/${SGW_VERSION}/couchbase-sync-gateway-community_${SGW_VERSION}_x86_64.deb"
fi
sudo dpkg -i "couchbase-sync-gateway-community_${SGW_VERSION}_x86_64.deb"
sudo mkdir -p /opt/sync_gateway

echo "Writing Sync Gateway config (bound to farm LAN 0.0.0.0:4984)..."
cat <<EOF | sudo tee "${SGW_CONFIG}"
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
      "sync": $(cat "${SCRIPT_DIR}/sync_function.js" | jq -Rs .)
    }
  }
}
EOF

echo "Starting Sync Gateway..."
"${SCRIPT_DIR}/start_syncgateway.sh"

LAN_IP=$(hostname -I | awk '{print $1}')
echo ""
echo "MyFarm Central DB & Sync Gateway are ready on the local farm LAN!"
echo "Sync Gateway URL for devices/robots: ws://${LAN_IP}:4984/${BUCKET_NAME}"
echo "Sync Username: ${RBAC_USER}"
