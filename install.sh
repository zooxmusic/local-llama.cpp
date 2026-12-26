#!/bin/bash
set -euo pipefail

usage() {
    printf 'Usage: %s {install|update|remove|start|stop|status|render} [config-file]\n' "${0##*/}"
}
die() { printf '%s\n' "$*" >&2; exit 1; }

action=${1:-}
case "$action" in
    -h|--help) usage; exit 0 ;;
    install|update|remove|start|stop|status|render) ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# -le 2 ]] || die "Pass at most one configuration file."
[[ $EUID -ne 0 ]] || die "Run as your regular account. The script prompts for sudo when needed."

config=${2:-"$HOME/.llama/server.conf"}
[[ -r $config ]] || die "Configuration not found: $config"
# This is a trusted, user-owned shell configuration file.
source "$config"

label=${SERVICE_LABEL:-local.zoox.llama.cpp}
[[ $label =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "Invalid service label: $label"
destination="/Library/LaunchDaemons/$label.plist"
job="system/$label"
data_dir=${BUILD_ROOT:-"$HOME/Library/Application Support/llama.cpp/builds"}
log_dir=${LOG_DIR:-"$HOME/Library/Logs/llama.cpp"}
key_file=${API_KEY_FILE:-"$HOME/.llama/api-key"}

loaded() { sudo launchctl print "$job" >/dev/null 2>&1; }
stop() {
    if loaded; then sudo launchctl bootout "$job"; fi
}
start() {
    [[ -f $destination ]] || die "Install $label first."
    if ! loaded; then sudo launchctl bootstrap system "$destination"; fi
}

case "$action" in
    start|stop|remove|status) sudo -v ;;
esac
case "$action" in
    start) start; exit ;;
    stop) stop; exit ;;
    status) sudo launchctl print "$job"; exit ;;
    remove) stop; sudo rm -f -- "$destination"; exit ;;
esac

server=${LLAMA_SERVER:-}
model=${MODEL_PATH:-}
[[ $model = /* && -r $model && -f $model ]] || die "Set MODEL_PATH to an absolute path to a readable GGUF."
for path in "$key_file" "$log_dir" "$data_dir"; do
    [[ $path = /* ]] || die "Use an absolute path: $path"
done
port=${LLAMA_PORT:-9931}
host=${LLAMA_HOST:-127.0.0.1}
extra_args=()
if declare -p LLAMA_ARGS >/dev/null 2>&1; then
    extra_args=("${LLAMA_ARGS[@]}")
fi
for arg in "${extra_args[@]}"; do
    case "$arg" in
        --api-key|--api-key=*|--api-key-file|--api-key-file=*)
            die "Set API_KEY_FILE in the config instead of passing an authentication flag."
            ;;
    esac
done

build_server() {
    [[ ${SOURCE_DIR:-} = /* && -f $SOURCE_DIR/CMakeLists.txt ]] ||
        die "Set SOURCE_DIR to the absolute path to your llama.cpp checkout."
    command -v cmake >/dev/null || die "CMake is required to build llama.cpp."
    local arch metal build_dir
    arch=$(uname -m)
    case "$arch" in
        x86_64) metal=OFF ;;
        arm64) metal=ON ;;
        *) die "Unsupported architecture: $arch" ;;
    esac
    mkdir -p "$data_dir"
    build_dir=$(mktemp -d "$data_dir/$arch.XXXXXX")
    cmake -S "$SOURCE_DIR" -B "$build_dir" \
        -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_BUILD_TYPE=Release \
        -DGGML_METAL="$metal" -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
    cmake --build "$build_dir" --config Release --target llama-server \
        --parallel "${BUILD_JOBS:-$(sysctl -n hw.logicalcpu)}"
    server="$build_dir/bin/llama-server"
}

if [[ $action = update || ( $action = install && -z $server ) ]]; then
    build_server
fi
[[ $server = /* && -f $server && -x $server ]] ||
    die "Set LLAMA_SERVER to an absolute path to an executable llama-server, or run install with SOURCE_DIR and no LLAMA_SERVER."
"$server" --version >&2

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
plist="$scratch/$label.plist"
plutil -create xml1 "$plist"
plutil -insert Label -string "$label" "$plist"
plutil -insert UserName -string "$(id -un)" "$plist"
plutil -insert WorkingDirectory -string "$HOME" "$plist"
plutil -insert ProgramArguments -array "$plist"
args=("$server" -m "$model" --host "$host" --port "$port" --api-key-file "$key_file")
for arg in "${args[@]}" "${extra_args[@]}"; do
    plutil -insert ProgramArguments -string "$arg" -append "$plist"
done
plutil -insert RunAtLoad -bool YES "$plist"
plutil -insert KeepAlive -bool YES "$plist"
plutil -insert StandardOutPath -string "$log_dir/$label.log" "$plist"
plutil -insert StandardErrorPath -string "$log_dir/$label.error.log" "$plist"
plutil -lint -s "$plist"

if [[ $action = render ]]; then
    cat "$plist"
    exit
fi

[[ -f $key_file && -s $key_file && -r $key_file ]] || die "Create a readable API key file at $key_file first."
[[ $(stat -f '%Lp' "$key_file") = 600 ]] || die "Set API key file permissions to 0600: $key_file"
mkdir -p "$log_dir"

publish() {
    local staged
    staged=$(sudo mktemp "/Library/LaunchDaemons/.$label.XXXXXX") || return
    if sudo install -o root -g wheel -m 0644 "$1" "$staged" &&
       sudo mv -f "$staged" "$destination"; then
        return 0
    fi
    sudo rm -f -- "$staged"
    return 1
}

sudo -v
if sudo test -f "$destination"; then
    sudo cat "$destination" > "$scratch/previous.plist"
fi
was_loaded=false
if loaded; then
    [[ -f $scratch/previous.plist ]] || die "The loaded job has no plist at $destination."
    sudo launchctl bootout "$job"
    was_loaded=true
fi

if ! publish "$plist" || ! sudo launchctl bootstrap system "$destination"; then
    if [[ -f $scratch/previous.plist ]]; then
        publish "$scratch/previous.plist" || die "Failed to restore $destination."
        if "$was_loaded"; then
            sudo launchctl bootstrap system "$destination" || die "Restored the old plist, but its service failed to load."
        fi
    else
        sudo rm -f -- "$destination"
    fi
    die "LaunchDaemon installation failed."
fi

printf 'Registered %s. Logs: %s/%s.log\n' "$job" "$log_dir" "$label"
