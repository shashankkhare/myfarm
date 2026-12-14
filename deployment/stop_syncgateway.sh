#!/bin/bash
echo "Stopping Sync Gateway..."
sudo systemctl stop sync_gateway &> /dev/null || true
sudo pkill -f "sync_gateway" &> /dev/null || true
echo "Sync Gateway stopped."
