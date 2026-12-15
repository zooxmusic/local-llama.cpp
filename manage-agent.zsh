#!/usr/bin/env zsh
# manage-agent.zsh — install/update/uninstall a launchd agent (macOS)

function serverPath() {
    local original_path = pwd
    cd "/usr/local/share/./*";
    local server_path = "${pwd}/llama-server"
    cd orignal_path
    return server_path
}
# --- Config: override from the environment if you like ---

function set_env() {
    mkdir -p "${HOME}/Library/LaunchAgents"
    source .env
}

function install_agent() {
    set_env();
    cat > "${PLIST_PATH}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
    <string>${SERVICE_LABEL}</string>
	<key>UserName</key>
	<string>${USER}</string>
	<key>ProgramArguments</key>
	<array>
		<string>${SERVER_PATH}</string>
		<string>-m</string>
		<string>${MODEL_PATH}</string>
		<string>--host</string>
		<string>0.0.0.0</string>
		<string>--port</string>
		<string>${LLAMA_PORT}</string>
		<string>--api-key</string>
		<string>${API_KEY}</string>
		<string>-c</string>
		<string>8192</string>
		<string>-t</string>
		<string>16</string>
		<string>--mlock</string>
        <string></string>
	</array>
	<key>RunAtLoad</key><true/>
	<key>KeepAlive</key><true/>
	<key>StandardOutPath</key>
	<string>${LOG_PATH}/llama-${LLAMA_MODEL}.log</string>
	<key>StandardErrorPath</key>
	<string>${LOG_PATH}/llama-${LLAMA_MODEL}.log</string>
</dict>
</plist>
EOF

    # Validate before loading — catches typos in the heredoc
    plutil -lint "${PLIST_PATH}" || die "Invalid plist"

    launchctl bootout   "${DOMAIN}/${SERVICE_LABEL}" 2>/dev/null || true
    launchctl bootstrap "${DOMAIN}" "${PLIST_PATH}"
    launchctl enable    "${DOMAIN}/${SERVICE_LABEL}"
    launchctl kickstart -k "${DOMAIN}/${SERVICE_LABEL}"
}