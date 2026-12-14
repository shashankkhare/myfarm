#!/bin/bash
echo "Starting Couchbase Server..."
sudo systemctl start couchbase-server
sleep 3
sudo systemctl is-active --quiet couchbase-server && echo "Couchbase Server is running." || echo "Failed to start Couchbase Server."
