#!/bin/bash
SGW_CONFIG="/opt/sync_gateway/sync_gateway.json"

if [ ! -f "${SGW_CONFIG}" ]; then
  echo "Error: Sync Gateway config not found at ${SGW_CONFIG}"
  exit 1
fi

sudo systemctl stop sync_gateway &> /dev/null || true
sudo pkill -f "sync_gateway" &> /dev/null || true
sleep 1

sudo sync_gateway "${SGW_CONFIG}" &
sleep 3

if pgrep -f "sync_gateway" &> /dev/null; then
  echo "Sync Gateway started on 0.0.0.0:4984."
else
  echo "Error: Failed to start Sync Gateway."
  exit 1
fi
