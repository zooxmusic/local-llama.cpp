#!/bin/zsh
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

script_name=${0:t}
script_directory=${0:A:h}
service_label="local.mabukka.llama.cpp"
service_target="system/$service_label"
legacy_label="local.llama.cpp"
daemon_directory="/Library/LaunchDaemons"
plist_path="$daemon_directory/$service_label.plist"
plist_template="$script_directory/$service_label.plist"
server_directory="/usr/local/share/llama.cpp"
log_directory="/usr/local/var/log"
output_log="$log_directory/$service_label.log"
error_log="$log_directory/$service_label.error.log"
llama_home="$HOME/.llama"
models_directory="$llama_home/models"
api_key_file="$llama_home/api-key"
working_directory="$llama_home/working-directory"
server_port=9931

default_model="SmolLM2-135M-Instruct-Q4_K_M.gguf"
model_revision="09816acd5d99df7be770d85ea30822623dab342c"
model_checksum="2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d"
model_url="https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/$model_revision/$default_model"

function main() {
    checkArgs "$@"
    case "$1" in
        install) reinstallServer ;;
        remove)  removeServer ;;
        start)   requireAppleSilicon; startServer ;;
        stop)    requireAppleSilicon; stopServer ;;
        status)  serverStatus ;;
        -h|--help) usage ;;
        *) usage >&2; exit 2 ;;
    esac
}

function removeServer() {
    requireAppleSilicon
    stopServer
    removeAll
}

function reinstallServer() {
    checkPrerequisites
    removeServer
    installServer
}

function installServer() {
    createDirectories
    prepareBuildDirectory
    trap 'rm -rf -- "$scratch"' EXIT
    generateApiKey
    ensureModel
    cloneFromGit
    configureBuild
    buildServer
    verifyBuild
    installBinary
    renderPlist
    installPlist
    startServer
}

function die() {
    printf '%s\n' "$*" >&2
    exit 1
}

function usage() {
    printf 'Usage: %s {install|remove|start|stop|status}\n' "$script_name"
}

function checkArgs() {
    (( $# == 1 )) || { usage >&2; exit 2; }
    (( EUID != 0 )) || die "Run as your normal user. The script calls sudo when needed."
}

function serviceLoaded() {
    local result=0
    sudo launchctl print "$1" >/dev/null 2>&1 || result=$?
    # launchctl returns 113 when the service is absent.
    (( result == 0 || result == 113 )) || die "Cannot check $1 (exit $result)."
    (( result == 0 ))
}

function requireAppleSilicon() {
    [[ $(uname -m) == arm64 ]] || die "This installer is for native Apple Silicon only."
}

function stopService() {
    if serviceLoaded "$1"; then
        sudo launchctl bootout "$1"
    fi
}

function stopServer() {
    stopService "$service_target"
    stopService "system/$legacy_label"
}

function prepareLogFile() {
    local logfile="$1"
    if [[ ! -w "$logfile" ]]; then
        sudo touch "$logfile"
        sudo chown "$(id -un):$(id -gn)" "$logfile"
    fi
}

function prepareLogs() {
    sudo mkdir -p "$log_directory"
    prepareLogFile "$output_log"
    prepareLogFile "$error_log"
}

function loadService() {
    if ! serviceLoaded "$service_target"; then
        sudo launchctl bootstrap system "$plist_path"
    fi
}

function startServer() {
    [[ -f "$plist_path" && -x "$server_directory/llama-server" ]] || die "Run install first."
    prepareLogs
    loadService
    waitForServer
}

function serverHealthy() {
    curl -fsS --noproxy '*' --max-time 2 "http://127.0.0.1:$server_port/health" >/dev/null 2>&1
}

function waitForServer() {
    local attempt
    for attempt in {1..30}; do
        if serverHealthy; then
            printf 'Server ready on 127.0.0.1:%s\n' "$server_port"
            return 0
        fi
        sleep 1
    done
    die "Health check failed. See $error_log"
}

function removeAll() {
    sudo rm -f -- "$plist_path" "$daemon_directory/$legacy_label.plist"
    # Only the installed binaries and old numbered releases. Leave ~/.llama intact.
    sudo rm -rf -- "$server_directory" /usr/local/share/llama-current /usr/local/share/llama-b<->(N/)
}

function generateApiKey() {
    [[ ! -L "$api_key_file" ]] || die "Refusing an API key symlink."
    if [[ ! -s "$api_key_file" ]]; then
        (umask 077; openssl rand -hex 24 >| "$api_key_file")
    fi
    [[ -f "$api_key_file" && -r "$api_key_file" ]] || die "Expected a readable API key file."
    chmod 600 "$api_key_file"
}

function hasModel() {
    local model
    for model in "$models_directory"/**/*.gguf(N.); do
        if [[ ${model:t} != mmproj* && -s "$model" ]]; then
            return 0
        fi
    done
    return 1
}

function verifyModelDownload() {
    local digest
    digest=$(shasum -a 256 "$scratch/model.part")
    [[ ${digest%% *} == "$model_checksum" ]] || die "Model checksum failed."
}

function downloadDefaultModel() {
    curl -fL --retry 3 --output "$scratch/model.part" "$model_url"
    verifyModelDownload
    mv "$scratch/model.part" "$models_directory/$default_model"
}

function ensureModel() {
    if ! hasModel; then
        downloadDefaultModel
    fi
}

function cloneFromGit() {
    git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "$source_directory"
}

function configureBuild() {
    cmake -S "$source_directory" -B "$build_directory" \
        -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON \
        -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
}

function buildServer() {
    cmake --build "$build_directory" --config Release --target llama-server --parallel
}

function verifyBuild() {
    "$build_directory/bin/llama-server" --version
}

function installBinary() {
    sudo install -d -o root -g wheel -m 0755 "$server_directory"
    sudo install -o root -g wheel -m 0755 "$build_directory/bin/llama-server" "$server_directory/"
}

function renderPlist() {
    # launchd requires literal paths. Substitute only the two account fields.
    local plist
    plist=$(<"$plist_template")
    plist=${plist//\$HOME/$HOME}
    plist=${plist//\$USER/$(id -un)}
    print -r -- "$plist" > "$scratch/$service_label.plist"
}

function installPlist() {
    sudo install -o root -g wheel -m 0644 "$scratch/$service_label.plist" "$plist_path"
}

function createDirectories() {
    mkdir -p "$models_directory" "$working_directory"
}

function prepareBuildDirectory() {
    scratch=$(mktemp -d "$llama_home/install.XXXXXXXX")
    source_directory="$scratch/source"
    build_directory="$scratch/build"
}

function checkPrerequisites() {
    [[ -r "$plist_template" ]] || die "Missing $plist_template"
    local tool
    for tool in git cmake curl openssl shasum; do
        command -v "$tool" >/dev/null || die "Install $tool first."
    done
    xcode-select -p >/dev/null || die "Install the Xcode Command Line Tools first."
}

function serverStatus() {
    sudo launchctl print "$service_target"
}

main "$@"
