#!/bin/zsh
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"

script_name=${0:t}
service_label="local.mabukka.llama.cpp"
service_target="system/$service_label"
legacy_label="local.llama.cpp"
daemon_directory="/Library/LaunchDaemons"
plist_path="$daemon_directory/$service_label.plist"
server_directory="/usr/local/share/llama.cpp"
log_directory="/usr/local/var/log"
llama_home="$HOME/.llama"
models_directory="$llama_home/models"
api_key_file="$llama_home/api-key"
working_directory="$llama_home/working-directory"
server_port=9931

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

# Only a missing job counts as stopped. Permission errors must stop the script.
function serviceLoaded() {
    local result
    if sudo launchctl print "$1" >/dev/null 2>&1; then
        return 0
    else
        result=$?
        (( result == 113 )) || die "Cannot check $1 (launchctl exit $result)."
        return 1
    fi
}

function requireAppleSilicon() {
    [[ $(uname -m) == arm64 ]] || die "This installer is for native Apple Silicon only."
}

function stopServer() {
    local target
    for target in "$service_target" "system/$legacy_label"; do
        if serviceLoaded "$target"; then
            sudo launchctl bootout "$target"
        fi
    done
}

function startServer() {
    [[ -f "$plist_path" && -x "$server_directory/llama-server" ]] || die "Run install first."
    local logfile
    for logfile in "$log_directory/$service_label.log" "$log_directory/$service_label.error.log"; do
        if [[ ! -w "$logfile" ]]; then
            sudo touch "$logfile"
            sudo chown "$(id -un):$(id -gn)" "$logfile"
        fi
    done
    if ! serviceLoaded "$service_target"; then
        sudo launchctl bootstrap system "$plist_path"
    fi
    local attempt
    for attempt in {1..30}; do
        if curl -fsS --noproxy '*' --max-time 2 "http://127.0.0.1:$server_port/health" >/dev/null 2>&1; then
            printf 'Server ready on 127.0.0.1:%s\n' "$server_port"
            return 0
        fi
        sleep 1
    done
    die "Health check failed. See $log_directory/$service_label.error.log"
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

function ensureModel() {
    local model
    for model in "$models_directory"/**/*.gguf(N.); do
        [[ ${model:t} == mmproj* || ! -s "$model" ]] || return 0
    done
    local name="SmolLM2-135M-Instruct-Q4_K_M.gguf"
    local revision="09816acd5d99df7be770d85ea30822623dab342c"
    local checksum="2e8040ceae7815abe0dcb3540b9995eaa1fa0d2ca9e797d0a635ae4433c68c2d"
    local url="https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/$revision/$name"
    curl -fL --retry 3 --output "$scratch/model.part" "$url"
    local digest
    digest=$(shasum -a 256 "$scratch/model.part")
    [[ ${digest%% *} == "$checksum" ]] || die "Model checksum failed."
    mv "$scratch/model.part" "$models_directory/$name"
}

function buildServer() {
    local source_directory="$scratch/source"
    local build_directory="$scratch/build"
    git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "$source_directory"
    cmake -S "$source_directory" -B "$build_directory" \
        -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON \
        -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
    cmake --build "$build_directory" --config Release --target llama-server \
        --parallel
    "$build_directory/bin/llama-server" --version
    sudo install -d -o root -g wheel -m 0755 "$server_directory"
    sudo install -o root -g wheel -m 0755 "$build_directory/bin/llama-server" "$server_directory/"
}

function installPlist() {
    local plist="$scratch/$service_label.plist"
    local arg
    local -a arguments=(
        "$server_directory/llama-server" --models-dir "$models_directory"
        --host 127.0.0.1 --port "$server_port" --api-key-file "$api_key_file" -c 8192
    )
    plutil -create xml1 "$plist"
    plutil -insert Label -string "$service_label" "$plist"
    plutil -insert UserName -string "$(id -un)" "$plist"
    plutil -insert WorkingDirectory -string "$working_directory" "$plist"
    plutil -insert ProgramArguments -array "$plist"
    for arg in "${arguments[@]}"; do
        plutil -insert ProgramArguments -string "$arg" -append "$plist"
    done
    plutil -insert RunAtLoad -bool YES "$plist"
    plutil -insert KeepAlive -bool YES "$plist"
    plutil -insert StandardOutPath -string "$log_directory/$service_label.log" "$plist"
    plutil -insert StandardErrorPath -string "$log_directory/$service_label.error.log" "$plist"
    plutil -lint -s "$plist"
    sudo install -o root -g wheel -m 0644 "$plist" "$plist_path"
}

function installServer() {
    mkdir -p "$models_directory" "$working_directory"
    sudo mkdir -p "$log_directory"
    scratch=$(mktemp -d "$llama_home/install.XXXXXXXX")
    trap 'rm -rf -- "$scratch"' EXIT
    generateApiKey
    ensureModel
    buildServer
    installPlist
    startServer
}

function checkPrerequisites() {
    local tool
    for tool in git cmake curl openssl shasum plutil; do
        command -v "$tool" >/dev/null || die "Install $tool first."
    done
    xcode-select -p >/dev/null || die "Install the Xcode Command Line Tools first."
}

checkArgs "$@"
case "$1" in
    -h|--help) usage ;;
    install|remove)
        requireAppleSilicon
        sudo -v
        if [[ $1 == install ]]; then checkPrerequisites; fi
        stopServer
        removeAll
        if [[ $1 == install ]]; then installServer; fi
        ;;
    start) requireAppleSilicon; startServer ;;
    stop) requireAppleSilicon; stopServer ;;
    status) sudo launchctl print "$service_target" ;;
    *) usage >&2; exit 2 ;;
esac
