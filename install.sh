#!/usr/bin/env bash
# agent-sandbox installer: asks a few questions on the first run, builds the shared base image
# and the image of each chosen agent (agents/<name>/), checks the sandbox and creates a desktop
# launcher with the app's own icon. See README.md.
#
# Run it again to update the apps, the Debian packages and the tools. Your answers are
# remembered in ~/.config/agent-sandbox/config (shared) and ~/.config/<agent>-sandbox/config.
set -euo pipefail
# Note: no "| grep -q" here. grep -q stops reading at the first match, the command before it
# then dies of SIGPIPE, and pipefail turns that into a failure.

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FILES=(compose.yaml seccomp.json install.sh base/Dockerfile base/agent-sandbox-init
       base/agent-sandbox-start base/agent-sandbox-selftest base/xdg-open
       base/containers.conf)
BASE_IMAGE=localhost/agent-sandbox-base:latest

CONFIG_ROOT="${XDG_CONFIG_HOME:-$HOME/.config}"           # not reachable from the containers
CONFIG_DIR="$CONFIG_ROOT/agent-sandbox"
CONFIG="$CONFIG_DIR/config"
CACHE_ROOT="${XDG_CACHE_HOME:-$HOME/.cache}"
BIN_DIR="$HOME/.local/bin"
APP_DIR="$HOME/.local/share/applications"
ICON_DIR="$HOME/.local/share/icons"

# Home network block: these ranges lead nowhere from inside the containers. That also keeps
# the agents apart: every agent's own network lies in 10.0.0.0/8.
#             private (RFC 1918)                  link-local/host  CGNAT/Tailscale
BLOCKED_NETS="10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10"

usage() {
  cat <<EOF
Usage: $0 [options]

Builds the sandbox for one or more agents (folders in agents/) and creates a launcher for
each. The first run asks a few questions; later runs reuse the answers and update everything.

Options:
  --agent NAME    install or update this agent (repeatable): $(agent_names | paste -sd' ' - | sed 's/ /, /g')
                  Without it you are asked; with --yes, all installed agents are updated.
  --reconfigure   ask the questions again
  --yes, -y       don't ask; use saved answers or the defaults
  --uninstall     remove launcher, container, image and settings of an agent. Without --agent
                  you are asked which; with --yes, all of them. Your data folders stay.
  --purge         with --uninstall: also delete the container home (login, settings, history).
                  The workspace with your files always stays.
  --help, -h      show this help
EOF
}

die() { echo "Error: $*" >&2; exit 1; }
info() { echo "==> $*"; }

# --- Agents ---------------------------------------------------------------------------------

agent_names() {
  local d n
  for d in "$PROJECT_DIR"/agents/*/; do
    n="$(basename "$d")"
    if [[ "$n" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] && [ -f "$d/agent.conf" ] && [ -f "$d/Dockerfile" ]; then
      echo "$n"
    fi
  done
}

# Reads agents/<agent>/agent.conf (plain KEY=value, never executed) into A_* variables and
# sets the names that belong to the agent.
load_agent() {
  local agent="$1" key value
  A_LABEL="" A_TITLE="" A_COMMENT="" A_NET_PREFIX="" A_APP_ID=""
  if ! agent_names | grep -x -- "$agent" >/dev/null; then
    die "unknown agent: $agent (available: $(agent_names | paste -sd' ' -))"
  fi
  while IFS='=' read -r key value; do
    case "$key" in
      LABEL) A_LABEL="$value" ;;
      TITLE) A_TITLE="$value" ;;
      COMMENT) A_COMMENT="$value" ;;
      NET_PREFIX) A_NET_PREFIX="$value" ;;
      APP_ID) A_APP_ID="$value" ;;
    esac
  done < "$PROJECT_DIR/agents/$agent/agent.conf"
  local text='^[A-Za-z0-9 ().,+-]+$'
  [[ "$A_LABEL" =~ $text ]] && [[ "$A_TITLE" =~ $text ]] && [[ "$A_COMMENT" =~ $text ]] ||
    die "agents/$agent/agent.conf: LABEL, TITLE and COMMENT must be plain text"
  [[ "$A_NET_PREFIX" =~ ^10\.([0-9]{1,3})\.([0-9]{1,3})$ ]] &&
    [ "${BASH_REMATCH[1]}" -le 255 ] && [ "${BASH_REMATCH[2]}" -le 255 ] ||
    die "agents/$agent/agent.conf: NET_PREFIX must look like 10.x.y"
  [ -z "$A_APP_ID" ] || [[ "$A_APP_ID" =~ ^[A-Za-z0-9._-]+$ ]] ||
    die "agents/$agent/agent.conf: APP_ID may only contain letters, digits, . _ -"

  NAME="$agent-sandbox"                   # container, image, network, launcher, settings
  IMAGE="localhost/$NAME:latest"
  AGENT_CONFIG_DIR="$CONFIG_ROOT/$NAME"
  AGENT_CONFIG="$AGENT_CONFIG_DIR/config"
  OVERRIDE="$AGENT_CONFIG_DIR/compose.override.yaml"
  STATE_DIR="$CACHE_ROOT/$NAME"
  LAUNCHER="$BIN_DIR/$NAME"
  DESKTOP_FILE="$APP_DIR/$NAME.desktop"
  # Podman: a network whose routes for the blocked ranges point to a gateway that doesn't exist
  NET="$NAME-net"
  NET_PREFIX="$A_NET_PREFIX"
  NET_DEAD="$NET_PREFIX.254"              # outside --ip-range, so never handed out
}

# DATA_DIR from an agent's settings file (empty if it isn't installed)
agent_data_dir() {
  local f="$CONFIG_ROOT/$1-sandbox/config"
  [ -f "$f" ] || return 0
  sed -n 's/^DATA_DIR=//p' "$f" | tail -n1
}

installed() { [ -n "$(agent_data_dir "$1")" ]; }

installed_agents() {
  local a
  for a in $(agent_names); do
    if installed "$a"; then echo "$a"; fi
  done
}

# --- Arguments ------------------------------------------------------------------------------

AGENTS=()
RECONFIGURE=0
ASSUME_YES=0
UNINSTALL=0
PURGE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --agent) [ $# -ge 2 ] || { usage >&2; exit 2; }; AGENTS+=("$2"); shift ;;
    --agent=*) AGENTS+=("${1#--agent=}") ;;
    --reconfigure) RECONFIGURE=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --purge) PURGE=1 ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
  shift
done
for a in "${AGENTS[@]}"; do load_agent "$a"; done     # unknown names stop here
[ "$PURGE" = 0 ] || [ "$UNINSTALL" = 1 ] || die "--purge only works together with --uninstall"

interactive() { [ "$ASSUME_YES" = 0 ] && [ -t 0 ]; }

# ask_choice VAR "question" default value=label...  (sets VAR to the chosen value)
ask_choice() {
  local var="$1" question="$2" default="$3"
  shift 3
  local options=("$@") i def=1 answer
  if ! interactive; then printf -v "$var" '%s' "$default"; return; fi
  echo
  echo "$question"
  for i in "${!options[@]}"; do
    [ "${options[i]%%=*}" = "$default" ] && def=$((i + 1))
    printf '  %d) %s\n' $((i + 1)) "${options[i]#*=}"
  done
  while :; do
    read -r -p "Choice [$def]: " answer || answer=""
    answer="${answer:-$def}"
    if [[ "$answer" =~ ^[0-9]+$ ]] && [ "$answer" -ge 1 ] && [ "$answer" -le "${#options[@]}" ]; then
      break
    fi
    echo "Please enter a number from 1 to ${#options[@]}."
  done
  printf -v "$var" '%s' "${options[answer - 1]%%=*}"
}

# ask_yes VAR "question" default(yes|no)
ask_yes() {
  local var="$1" question="$2" default="$3" answer hint
  if ! interactive; then printf -v "$var" '%s' "$default"; return; fi
  if [ "$default" = yes ]; then hint="Y/n"; else hint="y/N"; fi
  while :; do
    echo
    read -r -p "$question [$hint]: " answer || answer=""
    case "${answer,,}" in
      "") printf -v "$var" '%s' "$default"; return ;;
      y|yes) printf -v "$var" yes; return ;;
      n|no) printf -v "$var" no; return ;;
    esac
  done
}

# ask_text VAR "question" default
ask_text() {
  local var="$1" question="$2" default="$3" answer
  if ! interactive; then printf -v "$var" '%s' "$default"; return; fi
  echo
  read -r -p "$question [${default:-none}]: " answer || answer=""
  if [ "$answer" = "-" ]; then answer=""; elif [ -z "$answer" ]; then answer="$default"; fi
  printf -v "$var" '%s' "$answer"
}

# --- Shared settings ------------------------------------------------------------------------

CONFIG_KEYS=(COLOR_SCHEME BUTTON_LAYOUT LOCALE BLOCK_LAN NESTED_SANDBOX CONTAINERS CHROMIUM GPU EXTRA_PACKAGES WAYLAND_RISK_OK)
HAVE_CONFIG=0
COLOR_SCHEME="" BUTTON_LAYOUT="" LOCALE="" BLOCK_LAN="" NESTED_SANDBOX="" CONTAINERS=""
CHROMIUM="" GPU="" EXTRA_PACKAGES="" WAYLAND_RISK_OK=""

# Plain KEY=value lines; read as data, never executed. Before the project covered more than
# one agent, everything lived in ~/.config/claude-sandbox/config; it is taken over from there.
load_config() {
  local file="$CONFIG" key value
  if [ ! -f "$file" ]; then file="$CONFIG_ROOT/claude-sandbox/config"; fi
  [ -f "$file" ] || return 0
  while IFS='=' read -r key value; do
    case "$key" in
      COLOR_SCHEME|BUTTON_LAYOUT|LOCALE|BLOCK_LAN|NESTED_SANDBOX|CONTAINERS|CHROMIUM|GPU|EXTRA_PACKAGES|WAYLAND_RISK_OK)
        printf -v "$key" '%s' "$value" ;;
    esac
  done < "$file"
  # an agent's settings file without these keys doesn't count as shared settings
  if [ -n "$COLOR_SCHEME" ]; then HAVE_CONFIG=1; fi
}

save_config() {
  mkdir -p "$CONFIG_DIR"
  local key
  {
    echo "# agent-sandbox settings for all agents, written by install.sh."
    echo "# Change them with: install.sh --reconfigure"
    for key in "${CONFIG_KEYS[@]}"; do printf '%s=%s\n' "$key" "${!key}"; done
  } > "$CONFIG"
}

save_agent_config() {
  mkdir -p "$AGENT_CONFIG_DIR"
  {
    echo "# $NAME settings, written by install.sh. Change them with: install.sh --agent ${NAME%-sandbox} --reconfigure"
    printf 'DATA_DIR=%s\n' "$DATA_DIR"
  } > "$AGENT_CONFIG"
}

validate_config() {
  case "$COLOR_SCHEME" in prefer-dark|default) ;; *) die "invalid COLOR_SCHEME: $COLOR_SCHEME" ;; esac
  case "$BUTTON_LAYOUT" in
    appmenu:close|appmenu:minimize,maximize,close|close,minimize,maximize:appmenu) ;;
    *) die "invalid BUTTON_LAYOUT: $BUTTON_LAYOUT" ;;
  esac
  [[ "$LOCALE" =~ ^(C\.UTF-8|[A-Za-z]+(_[A-Za-z]+)?\.UTF-8(@[a-z]+)?)$ ]] || die "invalid LOCALE: $LOCALE"
  local flag
  for flag in BLOCK_LAN NESTED_SANDBOX CONTAINERS CHROMIUM GPU WAYLAND_RISK_OK; do
    case "${!flag}" in yes|no) ;; *) die "$flag must be yes or no" ;; esac
  done
  [[ "$EXTRA_PACKAGES" =~ ^[a-z0-9.+\ -]*$ ]] || die "EXTRA_PACKAGES: only Debian package names, separated by spaces"
}

validate_data_dir() {
  [[ "$1" == /* ]] || die "the data folder must be an absolute path: $1"
  [[ "$1" =~ ^[A-Za-z0-9._/@+\ -]+$ ]] || die "the data folder path contains unsupported characters: $1"
}

# Host locale as a UTF-8 locale name, e.g. de_DE.utf8 -> de_DE.UTF-8,
# ca_ES.UTF-8@valencia stays as it is; empty if none
host_locale() {
  local l="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}" base mod=""
  if [[ "$l" == *@* ]]; then mod="@${l#*@}"; fi
  base="${l%%[.@]*}"
  case "$base" in ""|C|POSIX) return 0 ;; esac
  if [[ "$base" =~ ^[A-Za-z]+(_[A-Za-z]+)?$ ]] && [[ "$mod" =~ ^(@[a-z]+)?$ ]]; then echo "$base.UTF-8$mod"; fi
  return 0
}

# --- Podman ---------------------------------------------------------------------------------

check_podman() {
  command -v podman >/dev/null || die "Podman not found. Install podman and podman-compose."
  podman compose version >/dev/null 2>&1 ||
    die "'podman compose' doesn't work. Install podman-compose."
}

# --- Desktop --------------------------------------------------------------------------------

# The container gets the host's Wayland socket unfiltered. What an app can do with it is up to
# the compositor: some let every app record the screen, type into other windows and read the
# clipboard at any time. GNOME doesn't offer apps those protocols. Elsewhere you decide, once.
check_desktop() {
  case ":${XDG_CURRENT_DESKTOP:-}:" in *:GNOME:*) return 0 ;; esac
  if [ "$WAYLAND_RISK_OK" = yes ] && [ "$RECONFIGURE" = 0 ]; then return 0; fi
  {
    echo
    echo "Warning: this desktop (${XDG_CURRENT_DESKTOP:-unknown}) isn't GNOME."
    echo "Some Wayland compositors (e.g. niri, and others with the wlroots protocols) let every app"
    echo "record the screen, type into other windows and read the clipboard. An agent could use"
    echo "that to leave the sandbox. See Limitations in README.md."
  } >&2
  if ! interactive; then echo "Continuing, because you chose not to be asked." >&2; return 0; fi
  ask_yes WAYLAND_RISK_OK "Install anyway?" no
  [ "$WAYLAND_RISK_OK" = yes ] || { echo "Nothing was changed."; exit 1; }
}

# The launcher asks before it opens a link from the container; it needs a program for that
check_dialog() {
  if command -v zenity >/dev/null || command -v kdialog >/dev/null; then return 0; fi
  echo "Warning: neither zenity nor kdialog found. Links from the apps, sign-in pages included," >&2
  echo "won't open until you install one of them." >&2
}

# --- Uninstall ------------------------------------------------------------------------------

# Removes an image; says so if it stays (e.g. because another container uses it)
remove_image() {
  podman image exists "$1" || return 0
  podman rmi "$1" >/dev/null 2>&1 || echo "    Image $1 is still in use and stays." >&2
}

# Links such as claude:// that install_launcher bound to the launcher. Only lines that name
# nothing but this launcher.
remove_link_types() {
  local list="$CONFIG_ROOT/mimeapps.list"
  [ -f "$list" ] || return 0
  sed -i --follow-symlinks "\|^x-scheme-handler/[^=]*=$NAME\.desktop;\{0,1\}\$|d" "$list"
}

# Deletes the container home in a data folder, never the workspace next to it. Containers for
# tests leave files of other user IDs there, which only "podman unshare" can delete.
purge_home() {
  local dir
  [ -d "$1/home" ] || return 0
  dir="$(realpath "$1/home")"
  # never a folder that holds your own home, this project or the workspace
  case "$(realpath "$HOME")/" in "$dir"/*) die "$dir contains your home directory and stays." ;; esac
  case "$PROJECT_DIR/" in "$dir"/*) die "$dir contains this project and stays." ;; esac
  case "$(realpath -m "$1/workspace")/" in "$dir"/*) die "$dir contains the workspace and stays." ;; esac
  info "Deleting $dir"
  podman unshare rm -rf --one-file-system -- "$dir" 2>/dev/null ||
    rm -rf --one-file-system -- "$dir" ||
    echo "    Some files could not be deleted, see above." >&2
}

uninstall() {
  local agents=("${AGENTS[@]}") a ok d choice options=() data_dirs=() homes=()
  if [ "${#agents[@]}" -eq 0 ]; then mapfile -t agents < <(installed_agents); fi
  if [ "${#agents[@]}" -eq 0 ]; then echo "No agent is installed."; return 0; fi
  # several installed and none named with --agent: ask which
  if interactive && [ "${#AGENTS[@]}" -eq 0 ] && [ "${#agents[@]}" -gt 1 ]; then
    for a in "${agents[@]}"; do load_agent "$a"; options+=("$a=$A_LABEL"); done
    ask_choice choice "Uninstall which agent?" "${agents[0]}" "${options[@]}" "all=All of them"
    if [ "$choice" != all ]; then agents=("$choice"); fi
  fi
  for a in "${agents[@]}"; do
    d="$(agent_data_dir "$a")"
    if [ -n "$d" ]; then data_dirs+=("$d"); fi
    if [ -n "$d" ] && [ -d "$d/home" ]; then homes+=("$d/home"); fi
  done

  if interactive; then
    ask_yes ok "Remove launcher, container, image and settings of: ${agents[*]}?" no
    [ "$ok" = yes ] || { echo "Nothing was removed."; return 0; }
    if [ "${#homes[@]}" -gt 0 ]; then
      echo
      echo "The container home holds login, settings, history and caches:"
      printf '  %s\n' "${homes[@]}"
      ask_yes ok "Delete it as well? This can't be undone. Your workspace stays." no
      if [ "$ok" = yes ]; then PURGE=1; else PURGE=0; fi
    fi
  elif [ "$ASSUME_YES" = 0 ]; then
    die "no terminal to ask on. Add --yes to uninstall without questions."
  fi

  for a in "${agents[@]}"; do
    load_agent "$a"
    d="$(agent_data_dir "$a")"
    info "Removing $NAME"
    if command -v podman >/dev/null; then
      podman rm -f "$NAME" >/dev/null 2>&1 || true
      if podman container exists "$NAME"; then die "the container $NAME can't be removed: podman rm -f $NAME"; fi
      remove_image "$IMAGE"
      if podman network exists "$NET" && ! podman network rm "$NET" >/dev/null 2>&1; then
        echo "    Network $NET is still in use and stays." >&2
      fi
    fi
    if [ "$PURGE" = 1 ] && [ -n "$d" ]; then purge_home "$d"; fi
    remove_link_types
    rm -f "$LAUNCHER" "$DESKTOP_FILE" "$ICON_DIR/$NAME".* "$AGENT_CONFIG" "$OVERRIDE"
    rm -rf "$STATE_DIR"
    rmdir "$AGENT_CONFIG_DIR" 2>/dev/null || true
  done
  # the shared parts go with the last agent
  if [ -z "$(installed_agents)" ]; then
    if command -v podman >/dev/null; then remove_image "$BASE_IMAGE"; fi
    rm -f "$CONFIG"
    rmdir "$CONFIG_DIR" 2>/dev/null || true
  fi
  if command -v update-desktop-database >/dev/null; then update-desktop-database "$APP_DIR" || true; fi
  echo
  echo "Done."
  if [ "${#data_dirs[@]}" -gt 0 ]; then
    if [ "$PURGE" = 1 ]; then
      echo "Your workspaces are still in:"
      printf '  %s/workspace\n' "${data_dirs[@]}"
    else
      echo "Your data (logins, settings, workspaces) is still in:"
      printf '  %s\n' "${data_dirs[@]}"
    fi
    echo "Delete those folders yourself if you don't need them anymore."
  fi
}

# --- Per agent: compose file, image, check, launcher -----------------------------------------

write_override() {
  local devices=()
  info "Writing $OVERRIDE"
  if [ "$GPU" = yes ] && [ -d /dev/dri ]; then devices+=(/dev/dri); fi
  if [ "$CONTAINERS" = yes ]; then
    if [ -c /dev/net/tun ]; then
      devices+=(/dev/net/tun)
    else
      echo "    Warning: /dev/net/tun is missing on this computer. Containers for tests only work"
      echo "    with --network=host until it exists (modprobe tun) and you run install.sh again."
    fi
  fi
  {
    echo "# Generated by install.sh, overwritten on every run. Change settings with: install.sh --reconfigure"
    echo "services:"
    echo "  sandbox:"
    echo "    image: $IMAGE"
    echo "    container_name: $NAME"
    echo "    hostname: $NAME"
    echo "    volumes:"
    echo "      # container home: app data, login, settings. Empty it = logged out, everything reset."
    echo "      - \"$DATA_DIR/home:/home/claudeuser\""
    echo "      # working folder, also at its host path so drag and drop from the host file manager"
    echo "      # works (Wayland passes host paths)"
    echo "      - \"$DATA_DIR/workspace:/home/claudeuser/workspace\""
    echo "      - \"$DATA_DIR/workspace:$DATA_DIR/workspace\""
    echo "    userns_mode: keep-id             # your user is claudeuser inside, no root anywhere"
    if [ "$BLOCK_LAN" = yes ] || [ "$CONTAINERS" = yes ]; then echo "    environment:"; fi
    if [ "$CONTAINERS" = yes ]; then
      echo "      SANDBOX_CONTAINERS: \"1\"          # agent-sandbox-init starts the Podman service"
      echo "      SANDBOX_PODMAN_DIR: /run/agent-podman"
      echo "      CONTAINER_HOST: unix:///run/agent-podman/service/podman.sock"
      echo "      DOCKER_HOST: unix:///run/agent-podman/service/podman.sock"
    fi
    if [ "$BLOCK_LAN" = yes ]; then
      echo "      SANDBOX_BLOCKED_NETS: \"$BLOCKED_NETS\""
      echo "      SANDBOX_DEAD_GW: \"$NET_DEAD\"     # for agent-sandbox-selftest"
      echo "    networks:"
      echo "      - sandbox"
    fi
    if [ "$CONTAINERS" = yes ]; then
      echo "    # Containers for tests: SETUID and SETGID let the Podman service inside use more than"
      echo "    # one user ID; agent-sandbox-init takes them away from the app. The tmpfs holds"
      echo "    # Podman's runtime state, which must be gone after a restart."
      echo "    cap_add: [SETUID, SETGID]"
      echo "    tmpfs:"
      echo "      - /run/agent-podman:mode=1777"
    fi
    if [ "$NESTED_SANDBOX" = yes ]; then
      echo "    # Sandboxes inside the container (Chromium, bubblewrap): seccomp.json allows chroot in"
      echo "    # a user namespace of their own; a fresh /proc for bubblewrap needs /proc unmasked."
      echo "    security_opt:"
      echo "      - \"seccomp=$PROJECT_DIR/seccomp.json\""
      echo "      - \"unmask=/proc/*\""
    fi
    if [ "${#devices[@]}" -gt 0 ]; then
      echo "    devices:"
      printf '      - %s\n' "${devices[@]}"
    fi
    if [ "$GPU" = yes ] && [ -d /dev/dri ]; then
      echo "    group_add:"
      echo "      - keep-groups"
    fi
    if [ "$BLOCK_LAN" = yes ]; then
      echo "# external: if the network is missing, the container doesn't start (instead of starting unblocked)"
      echo "networks:"
      echo "  sandbox:"
      echo "    external: true"
      echo "    name: $NET"
    fi
  } > "$OVERRIDE"
}

compose() { podman compose -p "$NAME" -f "$PROJECT_DIR/compose.yaml" -f "$OVERRIDE" "$@"; }

# Reads files from the agent's image (as claudeuser, without network)
in_image() { podman run --rm --network none --user claudeuser "$IMAGE" "$@"; }

image_id() { podman image inspect -f '{{.Id}}' "$1" 2>/dev/null || true; }

build_agent() {
  info "Building $IMAGE"
  local old_image
  old_image="$(image_id "$IMAGE")"
  # no --pull: the base image exists only locally (it was just built with --pull)
  podman build --format docker -t "$IMAGE" \
    --build-arg "BASE_IMAGE=$BASE_IMAGE" --build-arg "BUILD_DATE=$(date +%F)" \
    "$PROJECT_DIR/agents/${NAME%-sandbox}"

  # Remove the old container so the next start picks up the new image AND settings
  # (compose up would otherwise restart an existing container with its old configuration).
  # If the app is running, it quits. The data folder stays.
  if podman container inspect "$NAME" >/dev/null 2>&1; then
    info "Removing the old container"
    podman rm -f "$NAME" >/dev/null
  fi

  if [ "$BLOCK_LAN" = yes ]; then
    info "Creating network $NET (internet yes, home network and other agents no)"
    # Recreate it so changes above take effect. If other containers use it, it stays as it is.
    if podman network exists "$NET"; then
      podman network rm "$NET" >/dev/null 2>&1 || echo "    The network is in use and stays as it is."
    fi
    if ! podman network exists "$NET"; then
      local routes=() r
      for r in $BLOCKED_NETS; do routes+=(--route "$r,$NET_DEAD"); done
      podman network create --subnet "$NET_PREFIX.0/24" --gateway "$NET_PREFIX.1" \
        --ip-range "$NET_PREFIX.0/25" "${routes[@]}" "$NET" >/dev/null
    fi
  fi

  # Throwaway container with the real settings: no capabilities left, and the block works?
  info "Checking the sandbox"
  if ! compose run --rm sandbox agent-sandbox-selftest; then
    if [ "$BLOCK_LAN" = yes ]; then
      echo "Disconnect other containers from the network, then run again:" >&2
      echo "  podman network rm $NET && $PROJECT_DIR/install.sh --agent ${NAME%-sandbox}" >&2
    fi
    # Without the generated file the launcher can't start the container, so an existing
    # launcher doesn't start a sandbox that failed the check.
    rm -f "$OVERRIDE"
    die "the sandbox check failed, see above. $A_TITLE won't start until it passes."
  fi
  if [ "$BLOCK_LAN" = yes ]; then echo "    Home network blocked."; fi

  # Remove the previous image, otherwise one is left behind after every update. Without -f:
  # if something else still uses it, it stays.
  if [ -n "$old_image" ] && [ "$old_image" != "$(image_id "$IMAGE")" ]; then
    podman rmi "$old_image" >/dev/null 2>&1 || true
  fi
}

# From a MimeType= line only the app's own link types (claude://, codex://). An app may also ask
# for http, https or file types (ChatGPT does): it would become your default browser, and files
# from outside the workspace can't be opened in the container anyway.
own_link_types() {
  local types t out=""
  IFS=';' read -ra types <<< "$1"
  for t in "${types[@]}"; do
    case "$t" in
      x-scheme-handler/http|x-scheme-handler/https|x-scheme-handler/mailto|x-scheme-handler/file|x-scheme-handler/ftp) ;;
      x-scheme-handler/*) out+="$t;" ;;
    esac
  done
  echo "$out"
}

install_launcher() {
  info "Taking the desktop entry and icon from the image"
  local app src_desktop src_content icon_name mimetype categories src_icon icon_dest app_id
  app="$(in_image printenv SANDBOX_APP)"
  [[ "$app" =~ ^[A-Za-z0-9._-]+$ ]] || die "the image doesn't name its app (SANDBOX_APP)."
  src_desktop="$(in_image sh -c 'grep -l "^Exec=.*$1" /usr/share/applications/*.desktop 2>/dev/null | head -n1' sh "$app")"
  [ -n "$src_desktop" ] || die "no .desktop entry for $app found in the image."
  src_content="$(in_image cat "$src_desktop")"
  # first match = [Desktop Entry] section
  field() { printf '%s\n' "$src_content" | sed -n "/^$1=/{s///p;q}"; }
  icon_name="$(field Icon)"
  mimetype="$(own_link_types "$(field MimeType)")"
  categories="$(field Categories)"

  # Window app ID (GNOME matches window and dock icon by it). Order: APP_ID from you >
  # APP_ID in the agent's agent.conf (for apps whose ID can't be derived) >
  # Electron's own rule (desktopName from the app's package.json, otherwise its "name") >
  # StartupWMClass of the original entry (on Wayland often not the app ID) > the entry's name.
  app_id="${APP_ID:-$A_APP_ID}"
  if [ -z "$app_id" ]; then
    app_id="$(in_image python3 -I -c '
import glob, json, struct, sys
for a in glob.glob("/usr/lib/*/resources/app.asar") + glob.glob("/opt/*/resources/app.asar"):
    try:
        with open(a, "rb") as f:
            _, hsize, _, slen = struct.unpack("<IIII", f.read(16))
            n = json.loads(f.read(slen))["files"]["package.json"]
            f.seek(8 + hsize + int(n["offset"]))
            pj = json.loads(f.read(n["size"]))
    except Exception:
        continue
    name = pj.get("desktopName") or pj.get("name") or ""
    print(name[:-8] if name.endswith(".desktop") else name)
    sys.exit(0)
' 2>/dev/null || true)"
  fi
  if ! [[ "$app_id" =~ ^[A-Za-z0-9._-]+$ ]]; then app_id=""; fi
  if [ -z "$app_id" ]; then app_id="$(field StartupWMClass)"; fi
  if [ -z "$app_id" ]; then app_id="$(basename "$src_desktop" .desktop)"; fi
  echo "    App ID for the dock: $app_id"

  if [[ "$icon_name" == /* ]]; then
    src_icon="$icon_name"
  else
    # largest available size, SVG preferred
    src_icon="$(in_image sh -c '
      for d in scalable 1024x1024 512x512 256x256 128x128 64x64 48x48; do
        for f in /usr/share/icons/hicolor/$d/apps/$1.svg /usr/share/icons/hicolor/$d/apps/$1.png; do
          if [ -f "$f" ]; then echo "$f"; exit 0; fi
        done
      done
      ls /usr/share/pixmaps/"$1".* 2>/dev/null | head -n1' sh "$icon_name")"
  fi
  [ -n "$src_icon" ] || die "icon '$icon_name' not found in the image."
  rm -f "$ICON_DIR/$NAME".*
  icon_dest="$ICON_DIR/$NAME.${src_icon##*.}"
  in_image cat "$src_icon" > "$icon_dest"

  info "Launcher: $LAUNCHER"
  {
    echo '#!/usr/bin/env bash'
    echo '# agent-sandbox launcher, generated by install.sh. Starts the container or brings the'
    echo '# running window to the front. An argument (e.g. a login link after signing in in the'
    echo '# browser) is passed to the app.'
    echo 'set -Eeuo pipefail'
    printf 'NAME=%q\nTITLE=%q\nDATA_DIR=%q\nCOMPOSE_BASE=%q\nCOMPOSE_OVERRIDE=%q\nBLOCK_LAN=%q\n' \
      "$NAME" "$A_TITLE" "$DATA_DIR" "$PROJECT_DIR/compose.yaml" "$OVERRIDE" "$BLOCK_LAN"
    cat <<'EOF'
FIFO="$DATA_DIR/home/.agent-sandbox-open-url"
STATE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/$NAME"
LOG="$STATE_DIR/launcher.log"
mkdir -p "$STATE_DIR"

# A desktop launcher has no terminal: messages go to the log (kept below 1 MB), failures
# show a notification
if [ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 1048576 ]; then : > "$LOG"; fi
exec >>"$LOG" 2>&1
fail() {
  echo "$(date '+%F %T') $1"
  if command -v notify-send >/dev/null; then notify-send -i dialog-error "$TITLE" "$1" || true; fi
  exit 1
}
trap 'fail "Could not start $TITLE. Details: $LOG"' ERR

[ -n "${WAYLAND_DISPLAY:-}" ] || fail "$TITLE needs a Wayland session."
[ -f "$COMPOSE_BASE" ] || fail "$COMPOSE_BASE not found. Run install.sh again from the project folder."

compose() { podman compose -p "$NAME" -f "$COMPOSE_BASE" -f "$COMPOSE_OVERRIDE" "$@"; }
running() { [ "$(podman inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" = "true" ]; }

# Sets LINK_HOST if the link is one the launcher may offer to open, fails otherwise.
# http(s) only, and only characters a URL may contain: no spaces, control characters,
# backslashes or Unicode, which could make the dialog show something else than the browser opens.
# With the home network block on, the host browser must not become a way around it: no IP
# addresses in any notation (127.1, 0x7f.1, 2130706433, [::1]), no names without a dot
# (localhost, router) and no names that are only used in local networks.
# A public name can still lead to a private address. That is why the user is asked as well.
link_allowed() {
  local url="$1" host LC_ALL=C          # C: A-Z means just the ASCII letters
  local url_re='^[Hh][Tt][Tt][Pp][Ss]?://[][A-Za-z0-9._~:/?#@!$&'"'"'()*+,;=%-]+$'
  local name_re='^[a-z0-9_-]+(\.[a-z0-9_-]+)+$'
  LINK_HOST=""
  [ "${#url}" -le 4096 ] && [[ "$url" =~ $url_re ]] || return 1
  host="${url#*://}"
  host="${host%%[/?#]*}"
  case "$host" in ""|*@*) return 1 ;; esac       # https://bank.example@evil.example/
  host="${host,,}"
  if [ "$BLOCK_LAN" = yes ]; then
    if [[ "$host" =~ ^(.*):[0-9]*$ ]]; then host="${BASH_REMATCH[1]}"; fi
    host="${host%.}"
    [[ "$host" =~ $name_re ]] || return 1
    # browsers read a name whose last part is a number as an IPv4 address
    [[ "${host##*.}" =~ ^([0-9]+|0x[0-9a-f]*)$ ]] && return 1
    case "$host" in
      *.localhost|*.localdomain|*.local|*.lan|*.home|*.internal|*.intranet|*.corp|*.private) return 1 ;;
      *.home.arpa|*.test|*.ts.net) return 1 ;;            # ts.net: Tailscale
      # names that common home routers answer to
      fritz.box|*.fritz.box|speedport.ip|*.speedport.ip|easy.box|*.easy.box) return 1 ;;
    esac
  fi
  LINK_HOST="$host"
}

# Asks in a dialog on the host, outside the container's reach. No answer within two minutes, or
# no program to ask with, means no.
confirm_link() {
  local url="$1" shown text
  shown="${url:0:600}"
  if [ "${#url}" -gt 600 ]; then shown+=" ... (${#url} characters in total)"; fi
  text="$TITLE wants to open this link in your browser:

$LINK_HOST

$(printf '%s' "$shown" | fold -w 80)"
  if command -v zenity >/dev/null; then
    timeout 120 zenity --question --no-markup --default-cancel --title="$TITLE" \
      --ok-label="Open" --cancel-label="Don't open" --text="$text"
  elif command -v kdialog >/dev/null; then
    timeout 120 kdialog --title "$TITLE" --yes-label "Open" --no-label "Don't open" \
      --warningyesno "$text"
  else
    refused "Install zenity or kdialog, links can't be opened without." "$url"
    return 1
  fi
}

# refused "reason" ["link"]: the link goes into the log only, shortened and with everything
# unusual escaped, because the container chose it. The log stops growing at 1 MB.
refused() {
  if [ "$(stat -c %s "$LOG" 2>/dev/null || echo 0)" -lt 1048576 ]; then
    printf '%s link not opened: %s %q\n' "$(date '+%F %T')" "$1" "${2:0:200}" >> "$LOG"
  fi
  if command -v notify-send >/dev/null; then notify-send "$TITLE" "Link not opened. $1" || true; fi
}

# Opens links that the container asks for through the pipe in its home, in the host browser,
# after asking. One line per link, at most one per second.
# Runs in the background while the container runs, never twice.
url_watcher() {
  trap - ERR
  exec 9>"$STATE_DIR/url-watcher.lock"
  flock -n 9 || return 0
  if [ -L "$FIFO" ] || ! [ -p "$FIFO" ]; then
    rm -f "$FIFO"
    mkfifo -m 600 "$FIFO"
  fi
  exec 3<>"$FIFO"
  [ -p /dev/fd/3 ] || return 1          # pipe swapped in the meantime? Then read nothing.
  local i=0                             # wait up to 60 s for the container to start
  until running || [ "$i" -ge 60 ]; do sleep 1; i=$((i + 1)); done
  while running; do
    if IFS= read -r -t 5 url <&3; then
      # 3>&- 9>&-: a browser started here must not inherit the pipe and the lock. It would keep
      # the lock after the container is gone, and the next start would have no url_watcher.
      if ! link_allowed "$url"; then
        refused "It leads to your computer or home network, or isn't a valid web address." "$url" 3>&- 9>&-
      elif confirm_link "$url" 3>&- 9>&-; then
        xdg-open "$url" >/dev/null 2>&1 3>&- 9>&- || true
      else
        # drop what has queued up meanwhile, so a no isn't followed by a pile of dialogs
        i=0
        while [ "$i" -lt 1000 ] && IFS= read -r -t 0.1 _ <&3; do i=$((i + 1)); done
      fi
      sleep 1
    fi
  done
}

# Passes the call to the running app once it is ready (waits at most 60 s).
# Ready = the SingletonSocket of the Electron app in the container accepts connections, or for
# other apps the socket in XDG_RUNTIME_DIR that the image names (SANDBOX_APP_SOCKET, a pattern).
# Started too early, the call would become the main app itself, without the D-Bus and
# keyring from agent-sandbox-start.
in_app() {
  trap - ERR
  exec podman exec --user claudeuser -e HOME=/home/claudeuser "$NAME" sh -c '
    if [ -n "${SANDBOX_APP_SOCKET:-}" ]; then
      export XDG_RUNTIME_DIR="/tmp/runtime-$(id -u)"     # as in agent-sandbox-start
    fi
    ready() {
      if [ -n "${SANDBOX_APP_SOCKET:-}" ]; then
        for s in "$XDG_RUNTIME_DIR"/$SANDBOX_APP_SOCKET; do
          grep -qF -- "$s" /proc/net/unix && return 0
        done
        return 1
      fi
      for l in "$HOME"/.config/*/SingletonSocket; do
        s="$(readlink "$l")" && grep -qF -- "$s" /proc/net/unix && return 0
      done
      return 1
    }
    i=0
    until ready; do
      i=$((i + 1))
      if [ "$i" -gt 120 ]; then echo "The app is not ready after 60 s." >&2; exit 1; fi
      sleep 0.5
    done
    if [ -z "${SANDBOX_APP_SOCKET:-}" ] && ! unshare -Urpn --fork chroot / true 2>/dev/null; then
      set -- --no-sandbox "$@"
    fi
    exec setpriv --inh-caps=-all --ambient-caps=-all -- "$SANDBOX_APP" "$@"' sh "$@"
}

# Bind mount sources must exist, otherwise the container doesn't start
mkdir -p "$DATA_DIR/home" "$DATA_DIR/workspace"

if running; then
  url_watcher </dev/null >/dev/null 2>&1 &
  in_app "$@"
fi

url_watcher </dev/null >/dev/null 2>&1 &
compose up -d
if [ $# -gt 0 ]; then in_app "$@"; fi
EOF
  } > "$LAUNCHER"
  chmod +x "$LAUNCHER"
  # the pipe's name before the project covered more than Claude
  if [ -p "$DATA_DIR/home/.claude-sandbox-open-url" ]; then rm -f "$DATA_DIR/home/.claude-sandbox-open-url"; fi

  info "Desktop entry: $DESKTOP_FILE"
  {
    echo "[Desktop Entry]"
    echo "Type=Application"
    echo "Name=$A_TITLE"
    echo "Comment=$A_COMMENT"
    echo "Exec=\"$LAUNCHER\" %u"
    echo "Icon=$icon_dest"
    echo "Terminal=false"
    echo "StartupNotify=true"
    echo "StartupWMClass=$app_id"
    if [ -n "$categories" ]; then echo "Categories=$categories"; fi
    if [ -n "$mimetype" ];   then echo "MimeType=$mimetype"; fi
  } > "$DESKTOP_FILE"

  # Bind link types (e.g. claude://) to the launcher, so signing in in the browser comes back
  if command -v update-desktop-database >/dev/null; then update-desktop-database "$APP_DIR" || true; fi
  if [ -n "$mimetype" ] && command -v xdg-mime >/dev/null; then
    local types t
    IFS=';' read -ra types <<< "$mimetype"
    for t in "${types[@]}"; do
      if [ -n "$t" ]; then xdg-mime default "$NAME.desktop" "$t"; fi
    done
  fi
}

# --- Main -----------------------------------------------------------------------------------

for f in "${FILES[@]}"; do
  [ -f "$PROJECT_DIR/$f" ] || die "file missing in $PROJECT_DIR: $f"
done
[ -n "$(agent_names)" ] || die "no agents found in $PROJECT_DIR/agents"

if [ "$UNINSTALL" = 1 ]; then uninstall; exit 0; fi

[ "$(id -u)" != 0 ] || die "run this as your normal user, not as root."
[ -n "${WAYLAND_DISPLAY:-}" ] && [ -n "${XDG_RUNTIME_DIR:-}" ] ||
  die "no Wayland session found. agent-sandbox needs a Wayland desktop (X11 isn't supported)."

load_config
check_podman

# Which agents
if [ "${#AGENTS[@]}" -eq 0 ]; then
  mapfile -t INSTALLED < <(installed_agents)
  if interactive; then
    options=()
    if [ "${#INSTALLED[@]}" -gt 0 ]; then options+=("installed=Update the installed ones (${INSTALLED[*]})"); fi
    for a in $(agent_names); do
      load_agent "$a"
      if installed "$a"; then options+=("$a=$A_LABEL (update)"); else options+=("$a=$A_LABEL"); fi
    done
    if [ "${#INSTALLED[@]}" -gt 0 ]; then options+=("uninstall=Uninstall an agent"); fi
    default="installed"
    if [ "${#INSTALLED[@]}" -eq 0 ]; then default="$(agent_names | sed -n 1p)"; fi
    ask_choice choice "Which agent?" "$default" "${options[@]}"
    if [ "$choice" = uninstall ]; then uninstall; exit 0; fi
    if [ "$choice" = installed ]; then AGENTS=("${INSTALLED[@]}"); else AGENTS=("$choice"); fi
  else
    [ "${#INSTALLED[@]}" -gt 0 ] || die "no agent installed yet. Choose one with --agent ($(agent_names | paste -sd' ' -))."
    AGENTS=("${INSTALLED[@]}")
  fi
fi
mapfile -t AGENTS < <(printf '%s\n' "${AGENTS[@]}" | awk '!seen[$0]++')

# After the menu, so that uninstalling from it doesn't ask
check_desktop
check_dialog

if [ "$HAVE_CONFIG" = 0 ] || [ "$RECONFIGURE" = 1 ]; then
  if interactive; then
    echo
    echo "A few questions for all agents (Enter keeps the value in brackets)."
    echo "Change them later with --reconfigure."
  fi
  ask_choice COLOR_SCHEME "Color scheme of the apps and their dialogs:" "${COLOR_SCHEME:-prefer-dark}" \
    "prefer-dark=Dark" "default=Light"
  ask_choice BUTTON_LAYOUT "Window buttons:" "${BUTTON_LAYOUT:-appmenu:close}" \
    "appmenu:close=Close only (GNOME default)" \
    "appmenu:minimize,maximize,close=Minimize, maximize, close" \
    "close,minimize,maximize:appmenu=Close, minimize, maximize on the left"
  host_loc="$(host_locale)"
  if [ -n "$host_loc" ] && [ "$host_loc" != en_US.UTF-8 ]; then
    ask_choice LOCALE "Language of the apps:" "${LOCALE:-$host_loc}" \
      "$host_loc=Same as this computer ($host_loc)" "C.UTF-8=English"
  else
    LOCALE="${LOCALE:-C.UTF-8}"
  fi
  ask_yes BLOCK_LAN "Block access to your home network and this computer (internet stays available)?" \
    "${BLOCK_LAN:-yes}"
  ask_yes NESTED_SANDBOX "Let Chromium and the agents use their own sandboxes inside the container (adjusted seccomp profile, see README)?" \
    "${NESTED_SANDBOX:-yes}"
  if [ "$NESTED_SANDBOX" = yes ]; then
    ask_yes CONTAINERS "Let the agents run containers of their own for tests, e.g. databases (Podman inside the sandbox; needs a few more rights, see README)?" \
      "${CONTAINERS:-no}"
  fi
  ask_yes CHROMIUM "Install Chromium for browser tests (ng test, Playwright; about 125 MB download)?" \
    "${CHROMIUM:-yes}"
  ask_yes GPU "Use the GPU for rendering (/dev/dri; optional, software rendering works fine for chat)?" \
    "${GPU:-no}"
  ask_text EXTRA_PACKAGES "Extra Debian packages, separated by spaces (e.g. openssh-client gh; '-' for none)" \
    "$EXTRA_PACKAGES"
fi
NESTED_SANDBOX="${NESTED_SANDBOX:-yes}"
CONTAINERS="${CONTAINERS:-no}"
WAYLAND_RISK_OK="${WAYLAND_RISK_OK:-no}"
# Podman inside needs seccomp.json and the unmasked /proc as well
if [ "$NESTED_SANDBOX" != yes ]; then CONTAINERS=no; fi
validate_config

# Data folder per agent
declare -A DATA_DIRS
for a in "${AGENTS[@]}"; do
  load_agent "$a"
  DATA_DIR="$(agent_data_dir "$a")"
  if [ -z "$DATA_DIR" ] || [ "$RECONFIGURE" = 1 ]; then
    ask_text DATA_DIR "$A_TITLE: data folder (container home with the login, and the workspace)" \
      "${DATA_DIR:-$HOME/container/$NAME}"
    DATA_DIR="${DATA_DIR/#\~/$HOME}"
  fi
  validate_data_dir "$DATA_DIR"
  DATA_DIRS[$a]="$DATA_DIR"
done

# The launchers read compose.yaml from this folder on every start. If a container could
# write to it, it could give itself access to the host. Checked against every agent.
for a in $(agent_names); do
  d="${DATA_DIRS[$a]:-$(agent_data_dir "$a")}"
  [ -n "$d" ] || continue
  for sub in home workspace; do
    case "$PROJECT_DIR/" in
      "$(realpath -m "$d/$sub")"/*)
        {
          echo "Error: $PROJECT_DIR is writable from inside the $a container."
          echo "Check the files, copy them somewhere outside $d and run install.sh from there."
        } >&2
        exit 1 ;;
    esac
  done
done

save_config
for a in "${AGENTS[@]}"; do
  load_agent "$a"
  DATA_DIR="${DATA_DIRS[$a]}"
  save_agent_config
  mkdir -p "$DATA_DIR/home" "$DATA_DIR/workspace"
done
mkdir -p "$BIN_DIR" "$APP_DIR" "$ICON_DIR"

info "Building the base image (from $PROJECT_DIR/base)"
OLD_BASE="$(image_id "$BASE_IMAGE")"
# --format docker: the OCI format has no SHELL, some Podman versions then ignore the Dockerfile's
# (bash with pipefail) and use sh
podman build --pull --format docker -t "$BASE_IMAGE" \
  --build-arg "BUILD_DATE=$(date +%F)" \
  --build-arg "USER_UID=$(id -u)" --build-arg "USER_GID=$(id -g)" \
  --build-arg "COLOR_SCHEME=$COLOR_SCHEME" --build-arg "BUTTON_LAYOUT=$BUTTON_LAYOUT" \
  --build-arg "LOCALE=$LOCALE" --build-arg "INSTALL_CHROMIUM=$CHROMIUM" \
  --build-arg "INSTALL_PODMAN=$CONTAINERS" \
  --build-arg "EXTRA_PACKAGES=$EXTRA_PACKAGES" \
  "$PROJECT_DIR/base"

for a in "${AGENTS[@]}"; do
  load_agent "$a"
  DATA_DIR="${DATA_DIRS[$a]}"
  echo
  info "$A_TITLE"
  write_override
  build_agent
  install_launcher
done

# The old base image goes once no agent image uses it anymore
if [ -n "$OLD_BASE" ] && [ "$OLD_BASE" != "$(image_id "$BASE_IMAGE")" ]; then
  podman rmi "$OLD_BASE" >/dev/null 2>&1 || true
fi

echo
echo "Done. Start from your app menu:"
for a in "${AGENTS[@]}"; do
  load_agent "$a"
  echo "  $A_TITLE  (files for it go into ${DATA_DIRS[$a]}/workspace)"
done
