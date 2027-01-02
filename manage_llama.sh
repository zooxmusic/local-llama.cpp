#!/usr/bin/env zsh

set -euo pipefail


# Need to see if it is installed first (not sure of the best way but these all would exist
# /usr/local/share/llama-bXXXXX which would have a symlink pointint to it of
# /usr/local/share/llama-current/

# /Library/LaunchDaemons/local.mabukka.llama.cpp.plist

# ~/.llama/api-key
# ~/.llama/models/
# ~/.llama/server.conf
# ~/.llama/working-directory

# ~/Development/inference_engine/local-llama.cpp <- this is the source from git that would build the newest version by adding



# Basic flow

# checkArgs if not one of 

usage() {
    printf 'Usage: %s {install|update|remove|start|stop|status|render} [config-file]\n' "${0##*/}"
}

die() { printf '%s\n' "$*" >&2; exit 1; }

function checkArgs() {

}

function setVariables() {
    source ./server.conf
    action=${1:-}

}

function createNeededDir() {
    mkdir -p "$HOME/.llama"

}

case "$action" in
    -h|--help) usage; exit 0 ;;
    install|update|remove|start|stop|status|render) ;;
    *) usage >&2; exit 2 ;;
esac
[[ $# -le 2 ]] || die "Pass at most one configuration file."
[[ $EUID -ne 0 ]] || die "Run as your regular account. The script prompts for sudo when needed."


# Check if a file does NOT exist
if [[ ! -f "$HOME/.llama/server.conf" ]]; then
  cp "${0:A:h}/server.conf" "$HOME/.llama/"
fi

config=${2:-"$HOME/.llama/server.conf"}
[[ -r $config ]] || die "Configuration not found: $config"
# This is a trusted, user-owned shell configuration file.
source "$config"


# You may want to change this file name

function setVariables() {
    label=${SERVICE_LABEL:-local.llama.cpp}
    destination="/Library/LaunchDaemons/$label.plist"
    job="system/$label"
    port=${LLAMA_PORT:-9931}
    host=${LLAMA_HOST:-127.0.0.1}
    extra_args=()
    source_dir=${SOURCE_DIR:-"$HOME/Development/inference_engine/llama.cpp"}
    build_dir=${BUILD_ROOT:-"$source_dir/build"}
    install_root=/usr/local/share
    current="$install_root/llama-current"
    log_dir=${LOG_DIR:-/usr/local/var/log}
    key_file=${API_KEY_FILE:-"$HOME/.llama/api-key"}
}




function loaded() { 
    sudo launchctl print "$job" >/dev/null 2>&1; 
}
function stop() {
    if loaded; then sudo launchctl bootout "$job"; fi
}
function start() {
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

server=${LLAMA_SERVER:-"$current/llama-server"}
model=${MODEL_PATH:-}
if [[ -n $model ]]; then
    [[ $model = /* && -r $model && -f $model ]] || die "MODEL_PATH must point to a readable GGUF."
    model_args=(-m "$model")
else
    models_dir="${MODELS_DIR:-$HOME/.llama/models}"
    [[ $models_dir = /* ]] || die "MODELS_DIR must be an absolute path."
    mkdir -p "$models_dir"
    model_args=(--models-dir "$models_dir")
fi
for item in "$key_file" "$log_dir" "$build_dir" "$source_dir"; do
    [[ $item = /* ]] || die "Use an absolute path: $item"
done

if declare -p LLAMA_ARGS >/dev/null 2>&1; then
    extra_args=("${LLAMA_ARGS[@]}")
fi


build_server() {
    command -v git >/dev/null || die "Install Git first."
    command -v cmake >/dev/null || die "Install CMake first."
    if [[ ! -e $source_dir ]]; then
        mkdir -p "${source_dir:h}"
        git clone https://github.com/ggml-org/llama.cpp.git "$source_dir"
    elif [[ ! -f $source_dir/CMakeLists.txt ]]; then
        die "Expected a llama.cpp checkout in $source_dir."
    elif [[ $action == update ]]; then
        [[ -z $(git -C "$source_dir" status --porcelain) ]] || die "Local changes in $source_dir. Update stopped."
        git -C "$source_dir" pull --ff-only
    fi

    local metal
    case $(uname -m) in
        x86_64) metal=OFF ;;
        arm64) metal=ON ;;
        *) die "Unsupported architecture." ;;
    esac
    cmake -S "$source_dir" -B "$build_dir" \
        -DCMAKE_BUILD_TYPE=Release -DGGML_METAL="${GGML_METAL:-$metal}" \
        -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_INSTALL_RPATH='@loader_path' \
        -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF
    cmake --build "$build_dir" --config Release --target llama-server \
        --parallel "${BUILD_JOBS:-$(sysctl -n hw.logicalcpu)}"
}

build_number() {
    "$1" --version 2>&1 | sed -nE 's/^version: .*\(build ([0-9]+),.*/\1/p'
}

release=""
[[ $server = /* ]] || die "Set LLAMA_SERVER to an absolute path."
if [[ $action != render ]]; then
    if [[ $server == "$current/llama-server" && ( $action == update || ! -x $server ) ]]; then
        build_server
        number=$(build_number "$build_dir/bin/llama-server")
        [[ $number == <-> && $number != 0 ]] || die "Cannot determine the server build number."
        release="llama-b$number"
    elif [[ $action == update ]]; then
        die "Update requires the managed llama-current server."
    else
        "$server" --version >&2
    fi
fi

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
plist="$scratch/$label.plist"
plutil -create xml1 "$plist"
plutil -insert Label -string "$label" "$plist"
plutil -insert UserName -string "root" "$plist"
working_dir="$HOME/.llama/working-directory"
mkdir -p "$working_dir"
plutil -insert WorkingDirectory -string "$working_dir" "$plist"
plutil -insert ProgramArguments -array "$plist"
args=("$server" "${model_args[@]}" --host "$host" --port "$port" --api-key-file "$key_file")
for arg in "${args[@]}" "${extra_args[@]}"; do
    plutil -insert ProgramArguments -string "$arg" -append "$plist"
done
plutil -insert RunAtLoad -bool YES "$plist"
plutil -insert KeepAlive -bool YES "$plist"
plutil -insert StandardOutPath -string "$log_dir/llama.log" "$plist"
plutil -insert StandardErrorPath -string "$log_dir/llama.error.log" "$plist"
plutil -lint -s "$plist"

if [[ $action = render ]]; then
    cat "$plist"
    exit
fi

if [[ $action == install && ! -e $key_file ]]; then
    (umask 077 && setopt noclobber && openssl rand -hex 24 > "$key_file")
fi
[[ -f $key_file && -s $key_file && -r $key_file ]] || die "Create a readable API key file at $key_file first."
[[ $(stat -f '%Lp' "$key_file") = 600 ]] || die "Set API key file permissions to 0600: $key_file"
if [[ ! -d $log_dir ]]; then
    sudo install -d -o "$(id -un)" -g "$(id -gn)" -m 0755 "$log_dir"
fi

switch_build() {
    local link_dir
    link_dir=$(sudo mktemp -d "$install_root/.llama-link.XXXXXX") || return
    sudo ln -s "$1" "$link_dir/current" &&
        sudo mv -fh "$link_dir/current" "$current" || return
    sudo rmdir "$link_dir"
}

previous=""
if [[ -n $release ]]; then
    if [[ -L $current ]]; then
        previous=$(readlink "$current")
    elif [[ -e $current ]]; then
        die "$current must be a symlink."
    fi
    sudo mkdir -p "$install_root"
    if [[ ! -e "$install_root/$release" ]]; then
        staged_dir=$(sudo mktemp -d "$install_root/.llama-build.XXXXXX")
        sudo cp -RP "$build_dir/bin/." "$staged_dir/"
        sudo chmod 755 "$staged_dir"
        sudo mv "$staged_dir" "$install_root/$release"
    fi
    [[ $(build_number "$install_root/$release/llama-server") == "$number" ]] ||
        die "Copied server failed its version check."
fi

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

activate() {
    if [[ -n $release ]]; then
        switch_build "$release" || return 1
    fi
    publish "$plist" && sudo launchctl bootstrap system "$destination"
}

if ! activate; then
    if [[ -n $release && -L $current ]]; then
        if [[ -n $previous ]]; then
            switch_build "$previous" || die "Could not restore the previous build."
        else
            sudo unlink "$current"
        fi
    fi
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

printf 'Registered %s. Logs: %s/llama.log and %s/llama.error.log\n' "$job" "$log_dir" "$log_dir"
