#!/usr/bin/env zsh
#
# manage-app.zsh - A script to install, update, or remove a systemd service.
#
# Usage: sudo ./manage-app.zsh [install|update|uni stall]
# set the env variables
source .env

# --- Configuration ---
APP_NAME="my-app"
SERVICE_NAME="${APP_NAME}.service"
APP_BIN_PATH="/usr/local/bin/${APP_NAME}"
SERVICE_FILE_PATH="/etc/systemd/system/${SERVICE_NAME}"
# Directory where your app's source files are located
SOURCE_DIR="$(cd "$(dirname "$0")" && pwd)"
SERVICE_NAME="local.llama.Qwen3-30B-A3B-Q4_K_M"

# --- Helper Functions ---
log() {
    echo "[$(date +'%Y-%m-%d %H:%M:%S')] $*"
}

die() {
    log "ERROR: $*" >&2
    exit 1
}

check_root() {
    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root (e.g., use sudo)."
    fi
}

# --- Main Functions ---

install_app() {
    log "Starting installation of ${APP_NAME}..."

    # 1. Copy the application binary/script
    log "Copying application to ${APP_BIN_PATH}..."
    cp "${SOURCE_DIR}/${APP_NAME}" "${APP_BIN_PATH}" || die "Failed to copy app binary."
    chmod +x "${APP_BIN_PATH}" || die "Failed to make app binary executable."

    # 2. Create the systemd service unit file
    log "Creating systemd service unit at ${SERVICE_FILE_PATH}..."
    cat > "${SERVICE_FILE_PATH}" <<EOF
[Unit]
Description=My Custom Application
After=network.target

[Service]
Type=simple
ExecStart=${APP_BIN_PATH}
Restart=on-failure
User=root

[Install]
WantedBy=multi-user.target
EOF

    # 3. Reload systemd, enable and start the service
    log "Reloading systemd, enabling and starting ${SERVICE_NAME}..."
    systemctl daemon-reload || die "Failed to reload systemd."
    systemctl enable --now "${SERVICE_NAME}" || die "Failed to enable and start service."
    
    log "✅ Installation complete."
}

update_app() {
    log "Starting update of ${APP_NAME}..."

    # 1. Stop the running service
    log "Stopping ${SERVICE_NAME}..."
    systemctl stop "${SERVICE_NAME}" || log "Service was not running, continuing."

    # 2. Replace the application binary
    log "Updating application binary..."
    cp "${SOURCE_DIR}/${APP_NAME}" "${APP_BIN_PATH}" || die "Failed to update app binary."
    chmod +x "${APP_BIN_PATH}" || die "Failed to update permissions."

    # 3. If the service file itself changed, replace it (optional)
    # cp "${SOURCE_DIR}/${SERVICE_NAME}" "${SERVICE_FILE_PATH}"

    # 4. Reload systemd and restart the service
    log "Reloading systemd and restarting ${SERVICE_NAME}..."
    systemctl daemon-reload || die "Failed to reload systemd."
    systemctl start "${SERVICE_NAME}" || die "Failed to start service after update."

    log "✅ Update complete."
}

remove_app() {
    log "Starting to remove ${SERVICE_NAME}..."

    # 1. Stop and disable the service
    log "Stopping and disabling ${SERVICE_NAME}..."
    systemctl disable --now "${SERVICE_NAME}" 2>/dev/null || log "Service was not active or enabled."

    # 2. Remove the service unit file and application binary
    log "Removing service file and application files..."
    rm -f "${SERVICE_FILE_PATH}"
   # rm -f "${APP_BIN_PATH}"
    # Add any other files or directories to remove here

    # 3. Reload the systemd daemon and reset any failed state
    log "Reloading systemd daemon..."
    systemctl daemon-reload
    systemctl reset-failed 2>/dev/null || true

    log "✅ Uninstallation complete."
}

# --- Main Script Logic ---
check_root

case "$1" in
    install)
        install_service
        ;;
    update)
        update_service
        ;;
    remove|uninstall)
        remove_service
        ;;
    start)
        start_service
    *)
        echo "Usage: $0 {install|update|uninstall}" >&2
        exit 1
        ;;
esac

exit 0