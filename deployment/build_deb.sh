#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Builds a turnkey Debian package: myfarm-workstation_1.0.0_amd64.deb
# Installing the .deb automatically installs the Flutter Linux app AND triggers
# deployment/install_workstation.sh (Couchbase, Sync Gateway, Mosquitto,
# Ollama, and the MyFarm MCP Bot Runner).
# =============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
PKG_NAME="myfarm-workstation"
PKG_VERSION="1.0.0"
ARCH="amd64"
BUILD_DIR="${REPO_ROOT}/build/deb/${PKG_NAME}_${PKG_VERSION}_${ARCH}"

echo "[1/3] Building Flutter Linux release bundle..."
cd "${REPO_ROOT}"
flutter build linux --release

echo "[2/3] Staging Debian package filesystem..."
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}/DEBIAN"
mkdir -p "${BUILD_DIR}/opt/myfarm/app"
mkdir -p "${BUILD_DIR}/opt/myfarm/deployment"
mkdir -p "${BUILD_DIR}/usr/local/bin"
mkdir -p "${BUILD_DIR}/usr/share/applications"

cp -r "${REPO_ROOT}/build/linux/x64/release/bundle/"* "${BUILD_DIR}/opt/myfarm/app/"
cp -r "${REPO_ROOT}/deployment/"* "${BUILD_DIR}/opt/myfarm/deployment/"

cat <<'EOF' > "${BUILD_DIR}/usr/local/bin/myfarm"
#!/usr/bin/env bash
exec /opt/myfarm/app/myfarm "$@"
EOF
chmod +x "${BUILD_DIR}/usr/local/bin/myfarm"

cat <<'EOF' > "${BUILD_DIR}/usr/share/applications/myfarm.desktop"
[Desktop Entry]
Name=MyFarm Workstation
Comment=Offline-First Organic Farm GIS, Assets & AI Bots
Exec=/usr/local/bin/myfarm
Icon=applications-science
Terminal=false
Type=Application
Categories=Office;Science;
EOF

cat <<EOF > "${BUILD_DIR}/DEBIAN/control"
Package: ${PKG_NAME}
Version: ${PKG_VERSION}
Section: utils
Priority: optional
Architecture: ${ARCH}
Maintainer: MyFarm Team <admin@myfarm.local>
Depends: curl, wget, jq, python3, python3-venv, mosquitto
Description: MyFarm Turnkey Offline Organic Farm Workstation
 Installs the MyFarm Linux Workstation app and automatically provisions
 Couchbase Server, Sync Gateway, Mosquitto MQTT, Ollama, and the MyFarm
 MCP Bot Runner on boot.
EOF

cat <<'EOF' > "${BUILD_DIR}/DEBIAN/postinst"
#!/usr/bin/env bash
set -e
if [ "$1" = "configure" ]; then
  chmod +x /opt/myfarm/deployment/*.sh
  /opt/myfarm/deployment/install_workstation.sh
fi
EOF
chmod 0755 "${BUILD_DIR}/DEBIAN/postinst"

echo "[3/3] Building .deb package..."
OUT_DEB="${REPO_ROOT}/build/${PKG_NAME}_${PKG_VERSION}_${ARCH}.deb"
dpkg-deb --build "${BUILD_DIR}" "${OUT_DEB}"

echo ""
echo "Built turnkey installer: ${OUT_DEB}"
echo "Install on any Ubuntu/Debian Farm Workstation with:"
echo "  sudo apt install ${OUT_DEB}"
