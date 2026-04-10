#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------
# setup-ptt.sh
#
# One-shot installer for a local push-to-talk dictation workflow:
#   - installs/checks dependencies
#   - clones/builds whisper.cpp
#   - downloads a whisper model
#   - writes ~/.local/bin/ptt-dictate
#   - optionally binds a GNOME hotkey
#
# Designed for typical Linux distros and both X11 + Wayland.
# ------------------------------------------------------------

# ----------------------------
# Defaults
# ----------------------------
WHISPER_FOLDER="${HOME}/whisper.cpp"
MODEL="base.en"
LANGUAGE="en"
HOTKEY="<Primary><Alt>space"
COMMAND_NAME="ptt-dictate"
HOTKEY_NAME="Push-to-talk dictation"
INSTALL_DEPS=1
SET_HOTKEY=1
FORCE=0

# ----------------------------
# Pretty printing
# ----------------------------
log()  { printf "\033[1;34m[INFO]\033[0m %s\n" "$*"; }
ok()   { printf "\033[1;32m[ OK ]\033[0m %s\n" "$*"; }
warn() { printf "\033[1;33m[WARN]\033[0m %s\n" "$*"; }
err()  { printf "\033[1;31m[ERR ]\033[0m %s\n" "$*" >&2; }
die()  { err "$*"; exit 1; }

# ----------------------------
# Usage
# ----------------------------
usage() {
  cat <<EOF
Usage:
  $0 [options]

Options:
  --whisper-folder PATH   Install or reuse whisper.cpp here
                          (default: ${WHISPER_FOLDER})
  --model NAME            whisper.cpp model to download
                          (default: ${MODEL})
  --language CODE         Language passed to whisper-cli
                          (default: ${LANGUAGE})
  --hotkey STRING         GNOME shortcut binding
                          (default: ${HOTKEY})
  --command-name NAME     Installed command name in ~/.local/bin
                          (default: ${COMMAND_NAME})
  --hotkey-name NAME      GNOME shortcut display name
                          (default: ${HOTKEY_NAME})
  --no-hotkey             Do not register a GNOME hotkey
  --no-install-deps       Only check dependencies, do not install them
  --force                 Allow reuse of an existing non-empty whisper folder
  -h, --help              Show this help

Examples:
  $0
  $0 --whisper-folder "\$HOME/whisper.cpp" --language de
  $0 --hotkey '<Primary><Alt>d'
  $0 --no-hotkey
EOF
}

# ----------------------------
# Parse args
# ----------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --whisper-folder)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      WHISPER_FOLDER="$2"
      shift 2
      ;;
    --model)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      MODEL="$2"
      shift 2
      ;;
    --language)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      LANGUAGE="$2"
      shift 2
      ;;
    --hotkey)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      HOTKEY="$2"
      shift 2
      ;;
    --command-name)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      COMMAND_NAME="$2"
      shift 2
      ;;
    --hotkey-name)
      [[ $# -ge 2 ]] || die "Missing value for $1"
      HOTKEY_NAME="$2"
      shift 2
      ;;
    --no-hotkey)
      SET_HOTKEY=0
      shift
      ;;
    --no-install-deps)
      INSTALL_DEPS=0
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1"
      ;;
  esac
done

# Expand ~ if present
WHISPER_FOLDER="${WHISPER_FOLDER/#\~/$HOME}"

# ----------------------------
# Basic checks
# ----------------------------
[[ "$MODEL" =~ \.en$ && "$LANGUAGE" != "en" ]] && warn "Model '${MODEL}' is English-only but language='${LANGUAGE}'. This may not work as intended."

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

have_clipboard_tool() {
  command -v wl-copy >/dev/null 2>&1 || command -v xclip >/dev/null 2>&1
}

run_as_root() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    "$@"
  else
    command -v sudo >/dev/null 2>&1 || die "'sudo' is required for automatic dependency installation"
    sudo "$@"
  fi
}

validate_whisper_folder() {
  local raw="$1"
  local resolved

  if command -v realpath >/dev/null 2>&1; then
    resolved="$(realpath -m -- "$raw")"
  else
    [[ "$raw" = /* ]] && resolved="$raw" || resolved="${PWD}/${raw}"
  fi

  [[ -n "$resolved" ]] || die "Resolved whisper folder path is empty"
  [[ "$resolved" != "/" ]] || die "Refusing to use '/' as whisper folder"
  [[ "$resolved" != "$HOME" ]] || die "Refusing to use '$HOME' as whisper folder"
  [[ "$resolved" != "/root" ]] || die "Refusing to use '/root' as whisper folder"

  local base
  base="$(basename -- "$resolved")"
  [[ "$base" != "." && "$base" != ".." ]] || die "Refusing suspicious whisper folder path: $resolved"

  printf '%s\n' "$resolved"
}

WHISPER_FOLDER="$(validate_whisper_folder "$WHISPER_FOLDER")"

detect_pkg_manager() {
  if command -v apt-get >/dev/null 2>&1; then
    echo "apt"
  elif command -v dnf >/dev/null 2>&1; then
    echo "dnf"
  elif command -v pacman >/dev/null 2>&1; then
    echo "pacman"
  elif command -v zypper >/dev/null 2>&1; then
    echo "zypper"
  else
    echo ""
  fi
}

install_packages() {
  local pm="$1"
  shift
  local pkgs=("$@")

  if [[ "${#pkgs[@]}" -eq 0 ]]; then
    return 0
  fi

  case "$pm" in
    apt)
      run_as_root apt-get update
      run_as_root apt-get install -y "${pkgs[@]}"
      ;;
    dnf)
      run_as_root dnf install -y "${pkgs[@]}"
      ;;
    pacman)
      run_as_root pacman -Sy --needed --noconfirm "${pkgs[@]}"
      ;;
    zypper)
      run_as_root zypper --non-interactive install "${pkgs[@]}"
      ;;
    *)
      die "No supported package manager found. Please install dependencies manually."
      ;;
  esac
}

ensure_dependencies() {
  local pm
  pm="$(detect_pkg_manager)"

  local missing=()

  # Core tools needed by the installer
  command -v git   >/dev/null 2>&1 || missing+=("git")
  command -v cmake >/dev/null 2>&1 || missing+=("cmake")

  # Need a compiler
  if ! command -v c++ >/dev/null 2>&1 && ! command -v g++ >/dev/null 2>&1 && ! command -v clang++ >/dev/null 2>&1; then
    missing+=("__CXX__")
  fi

  # Need a recorder for the generated script. We prefer arecord.
  if ! command -v arecord >/dev/null 2>&1 && ! command -v parec >/dev/null 2>&1 && ! command -v pw-record >/dev/null 2>&1; then
    missing+=("__RECORDER__")
  fi

  # Need at least one clipboard tool; the runtime script can fall back between them.
  have_clipboard_tool || missing+=("__CLIPBOARD__")

  # Optional but nice.
  if ! command -v notify-send >/dev/null 2>&1; then
    warn "notify-send not found; desktop notifications will be skipped"
  fi

  if [[ "${#missing[@]}" -eq 0 ]]; then
    ok "Required dependencies already present"
    return 0
  fi

  if [[ "$INSTALL_DEPS" -eq 0 ]]; then
    die "Missing dependencies: ${missing[*]} (rerun without --no-install-deps to install automatically)"
  fi

  [[ -n "$pm" ]] || die "Could not detect a supported package manager for automatic dependency installation"

  local pkgs=()
  case "$pm" in
    apt)
      pkgs+=(git cmake xclip wl-clipboard)
      if printf '%s\n' "${missing[@]}" | grep -qx "__CXX__"; then
        pkgs+=(build-essential)
      fi
      if printf '%s\n' "${missing[@]}" | grep -qx "__RECORDER__"; then
        pkgs+=(alsa-utils)
      fi
      if ! command -v notify-send >/dev/null 2>&1; then
        pkgs+=(libnotify-bin)
      fi
      ;;
    dnf)
      pkgs+=(git cmake xclip wl-clipboard)
      if printf '%s\n' "${missing[@]}" | grep -qx "__CXX__"; then
        pkgs+=(gcc-c++ make)
      fi
      if printf '%s\n' "${missing[@]}" | grep -qx "__RECORDER__"; then
        pkgs+=(alsa-utils)
      fi
      if ! command -v notify-send >/dev/null 2>&1; then
        pkgs+=(libnotify)
      fi
      ;;
    pacman)
      pkgs+=(git cmake xclip wl-clipboard)
      if printf '%s\n' "${missing[@]}" | grep -qx "__CXX__"; then
        pkgs+=(base-devel)
      fi
      if printf '%s\n' "${missing[@]}" | grep -qx "__RECORDER__"; then
        pkgs+=(alsa-utils)
      fi
      if ! command -v notify-send >/dev/null 2>&1; then
        pkgs+=(libnotify)
      fi
      ;;
    zypper)
      pkgs+=(git cmake xclip wl-clipboard)
      if printf '%s\n' "${missing[@]}" | grep -qx "__CXX__"; then
        pkgs+=(gcc-c++ make)
      fi
      if printf '%s\n' "${missing[@]}" | grep -qx "__RECORDER__"; then
        pkgs+=(alsa-utils)
      fi
      if ! command -v notify-send >/dev/null 2>&1; then
        pkgs+=(libnotify-tools)
      fi
      ;;
  esac

  # Deduplicate while preserving order
  local deduped=()
  local seen=" "
  for p in "${pkgs[@]}"; do
    if [[ "$seen" != *" $p "* ]]; then
      deduped+=("$p")
      seen="${seen}${p} "
    fi
  done

  log "Installing dependencies with ${pm}: ${deduped[*]}"
  install_packages "$pm" "${deduped[@]}"

  # Re-check essentials
  need_cmd git
  need_cmd cmake
  if ! command -v c++ >/dev/null 2>&1 && ! command -v g++ >/dev/null 2>&1 && ! command -v clang++ >/dev/null 2>&1; then
    die "C++ compiler still not found after installation"
  fi
  if ! command -v arecord >/dev/null 2>&1 && ! command -v parec >/dev/null 2>&1 && ! command -v pw-record >/dev/null 2>&1; then
    die "No supported recorder found after installation (need arecord, parec, or pw-record)"
  fi
  have_clipboard_tool || die "No supported clipboard tool found after installation (need wl-copy or xclip)"

  ok "Dependencies installed successfully"
}

# ----------------------------
# Whisper setup
# ----------------------------
setup_whisper_repo() {
  local folder="$1"

  folder="$(validate_whisper_folder "$folder")"

  if [[ -e "$folder" && ! -d "$folder" ]]; then
    die "Whisper path exists but is not a directory: $folder"
  fi

  if [[ -d "$folder/.git" ]]; then
    ok "Using existing git repository: $folder"
    return 0
  fi

  if [[ -d "$folder" ]] && [[ -n "$(find "$folder" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)" ]]; then
    if [[ "$FORCE" -ne 1 ]]; then
      die "Whisper folder exists and is non-empty, but is not a git repo: $folder (use --force only if you know what you're doing)"
    fi
    warn "Folder is non-empty; proceeding because --force was given"
  fi

  mkdir -p "$(dirname "$folder")"

  if [[ ! -d "$folder/.git" ]]; then
    log "Cloning whisper.cpp into $folder"
    rm -rf "$folder"
    git clone https://github.com/ggml-org/whisper.cpp "$folder"
  fi
}

build_whisper() {
  local folder="$1"

  need_cmd cmake

  log "Checking that CMake can configure whisper.cpp"
  (
    cd "$folder"
    cmake -S . -B build -DWHISPER_BUILD_EXAMPLES=ON
  ) >/dev/null

  log "Building whisper.cpp"
  (
    cd "$folder"
    cmake --build build -j
  ) >/dev/null

  [[ -x "$folder/build/bin/whisper-cli" ]] || die "Build finished, but whisper-cli was not found at $folder/build/bin/whisper-cli"
  ok "Built whisper-cli successfully"
}

download_model() {
  local folder="$1"
  local model="$2"

  [[ -x "$folder/models/download-ggml-model.sh" ]] || die "Model download script not found: $folder/models/download-ggml-model.sh"

  if [[ -f "$folder/models/ggml-${model}.bin" ]]; then
    ok "Model already present: $folder/models/ggml-${model}.bin"
    return 0
  fi

  log "Downloading whisper model: $model"
  (
    cd "$folder/models"
    ./download-ggml-model.sh "$model"
  )

  [[ -f "$folder/models/ggml-${model}.bin" ]] || die "Model download did not produce $folder/models/ggml-${model}.bin"
  ok "Model downloaded successfully"
}

# ----------------------------
# Install runtime script
# ----------------------------
install_ptt_script() {
  local whisper_folder="$1"
  local model="$2"
  local language="$3"
  local command_name="$4"

  local target="${HOME}/.local/bin/${command_name}"
  mkdir -p "${HOME}/.local/bin"

  cat > "$target" <<EOF
#!/usr/bin/env bash
set -euo pipefail

RUNTIME_ROOT="\${XDG_RUNTIME_DIR:-/tmp}"
RUNTIME_DIR="\${RUNTIME_ROOT}/${command_name}-\${UID}"
STATE_FILE="\${RUNTIME_DIR}/state"
AUDIO_FILE="\${RUNTIME_DIR}/audio.wav"
OUT_BASE="\${RUNTIME_DIR}/transcript"
ERROR_LOG="\${RUNTIME_DIR}/whisper.log"

WHISPER_DIR="${whisper_folder}"
WHISPER_BIN="\${WHISPER_DIR}/build/bin/whisper-cli"
MODEL="\${WHISPER_DIR}/models/ggml-${model}.bin"
LANGUAGE="${language}"

ensure_runtime_dir() {
  mkdir -p "\$RUNTIME_DIR"
  chmod 700 "\$RUNTIME_DIR"
}

notify() {
  if command -v notify-send >/dev/null 2>&1; then
    notify-send "Dictation" "\$1"
  fi
}

copy_to_clipboard() {
  if [[ "\${XDG_SESSION_TYPE:-}" == "wayland" ]]; then
    if command -v wl-copy >/dev/null 2>&1; then
      printf "%s" "\$1" | wl-copy
      return 0
    fi
  fi

  if command -v xclip >/dev/null 2>&1; then
    printf "%s" "\$1" | xclip -selection clipboard
    return 0
  fi

  if command -v wl-copy >/dev/null 2>&1; then
    printf "%s" "\$1" | wl-copy
    return 0
  fi

  echo "No clipboard tool found (need wl-copy or xclip)" >&2
  return 1
}

write_state() {
  local pid="\$1"
  local recorder="\$2"

  printf 'pid=%s\nrecorder=%s\n' "\$pid" "\$recorder" > "\$STATE_FILE"
}

load_state() {
  [[ -f "\$STATE_FILE" ]] || return 1

  local line key value
  STATE_PID=""
  STATE_RECORDER=""
  while IFS='=' read -r key value; do
    case "\$key" in
      pid) STATE_PID="\$value" ;;
      recorder) STATE_RECORDER="\$value" ;;
    esac
  done < "\$STATE_FILE"

  [[ -n "\${STATE_PID:-}" && -n "\${STATE_RECORDER:-}" ]] || return 1
}

pid_matches_recorder() {
  local pid="\$1"
  local recorder="\$2"
  local cmdline_file="/proc/\${pid}/cmdline"
  local cmdline

  [[ "\$pid" =~ ^[0-9]+$ ]] || return 1
  kill -0 "\$pid" 2>/dev/null || return 1
  [[ -r "\$cmdline_file" ]] || return 1

  cmdline="\$(tr '\0' ' ' < "\$cmdline_file" 2>/dev/null || true)"
  [[ "\$cmdline" == *"\$recorder"* ]]
}

stop_recorder() {
  local pid="\$1"
  local recorder="\$2"
  local waited=0
  local sent_term=0

  if ! pid_matches_recorder "\$pid" "\$recorder"; then
    rm -f "\$STATE_FILE"
    echo "Recorder state is stale or does not match the expected process" >&2
    exit 1
  fi

  kill -INT "\$pid" 2>/dev/null || true

  while pid_matches_recorder "\$pid" "\$recorder"; do
    sleep 0.1
    waited=\$((waited + 1))
    if (( waited >= 50 && sent_term == 0 )); then
      warn_msg="Recorder did not stop after SIGINT; sending SIGTERM"
      notify "\$warn_msg"
      echo "\$warn_msg" >&2
      kill -TERM "\$pid" 2>/dev/null || true
      sent_term=1
    fi
    if (( waited >= 100 )); then
      rm -f "\$STATE_FILE"
      echo "Recorder did not stop cleanly" >&2
      exit 1
    fi
  done
}

start_recording() {
  ensure_runtime_dir
  rm -f "\$AUDIO_FILE"
  rm -f "\${OUT_BASE}.txt" "\$ERROR_LOG"

  if command -v arecord >/dev/null 2>&1; then
    arecord -q -f S16_LE -c 1 -r 16000 -t wav "\$AUDIO_FILE" &
    local recorder="arecord"
  elif command -v parec >/dev/null 2>&1; then
    parec --rate=16000 --channels=1 --format=s16le --file-format=wav "\$AUDIO_FILE" &
    local recorder="parec"
  elif command -v pw-record >/dev/null 2>&1; then
    pw-record --rate 16000 --channels 1 --format s16 "\$AUDIO_FILE" &
    local recorder="pw-record"
  else
    echo "No supported recorder found (need arecord, parec, or pw-record)" >&2
    exit 1
  fi

  write_state "\$!" "\$recorder"
  notify "Recording..."
  printf "🎤 Recording...\\n"
}

stop_and_transcribe() {
  ensure_runtime_dir
  load_state || {
    rm -f "\$STATE_FILE"
    echo "Recorder state file is missing or invalid" >&2
    exit 1
  }

  stop_recorder "\$STATE_PID" "\$STATE_RECORDER"
  rm -f "\$STATE_FILE"

  rm -f "\${OUT_BASE}.txt"

  if [[ ! -x "\$WHISPER_BIN" ]]; then
    echo "whisper-cli not found: \$WHISPER_BIN" >&2
    exit 1
  fi

  if [[ ! -f "\$MODEL" ]]; then
    echo "Whisper model not found: \$MODEL" >&2
    exit 1
  fi

  printf "🧠 Transcribing...\\n"

  "\$WHISPER_BIN" \\
    -m "\$MODEL" \\
    -f "\$AUDIO_FILE" \\
    -l "\$LANGUAGE" \\
    -otxt \\
    -of "\$OUT_BASE" \\
    >"\$ERROR_LOG" 2>&1

  if [[ ! -f "\${OUT_BASE}.txt" ]]; then
    notify "Dictation failed"
    echo "No transcript file was produced" >&2
    if [[ -s "\$ERROR_LOG" ]]; then
      echo "whisper-cli output:" >&2
      cat "\$ERROR_LOG" >&2
    fi
    exit 1
  fi

  local text
  text="\$(sed '/^[[:space:]]*$/d' "\${OUT_BASE}.txt" | paste -sd' ' -)"

  if [[ -z "\${text//[[:space:]]/}" ]]; then
    notify "No speech detected"
    echo "No speech detected"
    exit 0
  fi

  copy_to_clipboard "\$text"
  notify "\$text"
  printf "%s\\n" "\$text"
}

ensure_runtime_dir

if [[ -f "\$STATE_FILE" ]]; then
  stop_and_transcribe
else
  start_recording
fi
EOF

  chmod +x "$target"
  ok "Installed runtime command: $target"

  case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *)
      warn "~/.local/bin is not on PATH in this shell"
      warn "Add this to your shell rc if needed:"
      warn "  export PATH=\"\$HOME/.local/bin:\$PATH\""
      ;;
  esac
}

# ----------------------------
# GNOME hotkey setup
# ----------------------------
strip_quotes() {
  local s="$1"
  s="${s#\'}"
  s="${s%\'}"
  printf "%s" "$s"
}

set_gnome_hotkey() {
  local binding="$1"
  local command_path="$2"
  local shortcut_name="$3"

  if ! command -v gsettings >/dev/null 2>&1; then
    warn "gsettings not found; skipping hotkey setup"
    return 0
  fi

  local desktop="${XDG_CURRENT_DESKTOP:-}"
  if [[ "$desktop" != *GNOME* ]]; then
    warn "Current desktop is not GNOME (${desktop:-unknown}); skipping hotkey setup"
    return 0
  fi

  local schema="org.gnome.settings-daemon.plugins.media-keys"
  local current
  current="$(gsettings get "$schema" custom-keybindings)"

  local existing_path=""
  local raw_paths
  raw_paths="$(printf '%s' "$current" | tr -d "[]," )"

  local p
  for p in $raw_paths; do
    p="$(strip_quotes "$p")"
    [[ -n "$p" ]] || continue

    local existing_cmd
    existing_cmd="$(gsettings get "${schema}.custom-keybinding:${p}" command 2>/dev/null || true)"
    existing_cmd="$(strip_quotes "$existing_cmd")"

    if [[ "$existing_cmd" == "$command_path" ]]; then
      existing_path="$p"
      break
    fi
  done

  if [[ -z "$existing_path" ]]; then
    local slot=""
    local i
    for i in $(seq 0 99); do
      local candidate="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom${i}/"
      if [[ "$current" != *"$candidate"* ]]; then
        slot="$candidate"
        break
      fi
    done
    [[ -n "$slot" ]] || die "Could not find a free GNOME custom shortcut slot"

    local new_list
    if [[ "$current" == "@as []" || "$current" == "[]" ]]; then
      new_list="['$slot']"
    else
      new_list="${current%]}"
      new_list="${new_list}, '$slot']"
    fi

    gsettings set "$schema" custom-keybindings "$new_list"
    existing_path="$slot"
    log "Created new GNOME shortcut slot: $existing_path"
  else
    log "Reusing existing GNOME shortcut slot: $existing_path"
  fi

  gsettings set "${schema}.custom-keybinding:${existing_path}" name "$shortcut_name"
  gsettings set "${schema}.custom-keybinding:${existing_path}" command "$command_path"
  gsettings set "${schema}.custom-keybinding:${existing_path}" binding "$binding"

  ok "GNOME hotkey configured: $binding -> $command_path"
}

# ----------------------------
# Main
# ----------------------------
log "Starting push-to-talk setup"
ensure_dependencies

setup_whisper_repo "$WHISPER_FOLDER"
build_whisper "$WHISPER_FOLDER"
download_model "$WHISPER_FOLDER" "$MODEL"

install_ptt_script "$WHISPER_FOLDER" "$MODEL" "$LANGUAGE" "$COMMAND_NAME"

if [[ "$SET_HOTKEY" -eq 1 ]]; then
  set_gnome_hotkey "$HOTKEY" "${HOME}/.local/bin/${COMMAND_NAME}" "$HOTKEY_NAME"
else
  log "Skipping hotkey setup (--no-hotkey)"
fi

cat <<EOF

------------------------------------------------------------
Setup complete
------------------------------------------------------------
Command:
  ${HOME}/.local/bin/${COMMAND_NAME}

Whisper folder:
  ${WHISPER_FOLDER}

Model:
  ${WHISPER_FOLDER}/models/ggml-${MODEL}.bin

Language:
  ${LANGUAGE}

Hotkey:
  $( [[ "$SET_HOTKEY" -eq 1 ]] && printf "%s" "$HOTKEY" || printf "not configured" )

How to use:
  1. Run your CLI tool, e.g.:
       codex
  2. Press the hotkey once to start recording
  3. Press it again to stop and transcribe
  4. Paste into the terminal:
       - Wayland terminal: usually Ctrl+Shift+V
       - X11 terminal: usually Ctrl+Shift+V
------------------------------------------------------------
EOF
