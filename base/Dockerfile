# agent-sandbox base image: everything the desktop agents share (Debian 13 slim, desktop
# libraries, file chooser, keyring, developer tools, sandbox user). Each agent's image builds
# on it (agents/<name>/Dockerfile) and adds just the app. Built by install.sh, see README.md.
FROM debian:13-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8

# Make pipes in RUN fail on errors
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# install.sh passes the current date. A new value invalidates the cache of every following
# step, so the Debian packages, the tools and the apps are updated on the first build of
# each day.
ARG BUILD_DATE=unset

# Packages
#   Electron runtime: GTK 3, NSS, sound, GBM, CUPS, X/Wayland helpers. Apps whose packages
#   leave some of them out (Abacus AI Desktop) still start.
#   xdg-desktop-portal, -gtk                  -> portals: file chooser (see below), settings
#                                                such as dark mode
#   dbus-daemon, dbus-session-bus-common      -> private D-Bus inside the container
#   gnome-keyring, libsecret-1-0              -> private keyring that holds the logins
#   nautilus                                  -> GTK 4 file chooser (see the portal setup below)
#   librsvg2-common                           -> SVG icons in GTK dialogs
#   gsettings-desktop-schemas, libglib2.0-bin -> GNOME settings (window buttons, color scheme)
#   iproute2                                  -> agent-sandbox-selftest checks the routes
#   fonts-noto-*                              -> fonts incl. emoji
#   Developer tools: python3-venv, procps, archives (unzip, zip, xz, bzip2, zstd), jq, less,
#   file, tree, patch, nano (editor for git), sqlite3, fd-find (fd), git-lfs,
#   build-essential, pkg-config, python3-dev  -> build native npm/pip packages (new Node
#                                                versions often have no prebuilt binaries)
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl wget gnupg \
      bubblewrap socat ripgrep git python3 python3-pip \
      libatomic1 iproute2 \
      libgtk-3-0t64 libnss3 libasound2t64 libgbm1 libdrm2 libcups2t64 libxkbcommon0 \
      libxcomposite1 libxdamage1 libxrandr2 libxfixes3 libxss1 libxtst6 libnotify4 \
      libatspi2.0-0t64 libuuid1 xdg-utils \
      xdg-desktop-portal xdg-desktop-portal-gtk \
      dbus-daemon dbus-session-bus-common gnome-keyring libsecret-1-0 \
      nautilus librsvg2-common gsettings-desktop-schemas libglib2.0-bin \
      fonts-noto-core fonts-noto-color-emoji \
      python3-venv procps jq less unzip zip xz-utils bzip2 zstd file tree patch nano sqlite3 \
      build-essential pkg-config python3-dev fd-find git-lfs \
    && rm -rf /var/lib/apt/lists/*

# GNOME settings inside the container (it can't see the host's): color scheme and window
# buttons, chosen in install.sh. On Wayland GTK reads them from GSettings, hence a schema
# override. GTK 3 also needs settings.ini for dark mode; GTK 4/libadwaita uses GSettings.
ARG COLOR_SCHEME=prefer-dark
ARG BUTTON_LAYOUT=appmenu:close
RUN case "$COLOR_SCHEME" in \
      prefer-dark) dark=1 ;; \
      default) dark=0 ;; \
      *) echo "COLOR_SCHEME must be prefer-dark or default" >&2; exit 1 ;; \
    esac && \
    if ! [[ "$BUTTON_LAYOUT" =~ ^[a-z,:]+$ ]]; then echo "invalid BUTTON_LAYOUT" >&2; exit 1; fi && \
    printf '%s\n' \
      '[org.gnome.desktop.wm.preferences]' \
      "button-layout='$BUTTON_LAYOUT'" \
      '' \
      '[org.gnome.desktop.interface]' \
      "color-scheme='$COLOR_SCHEME'" \
      > /usr/share/glib-2.0/schemas/90_agent-sandbox.gschema.override && \
    glib-compile-schemas /usr/share/glib-2.0/schemas && \
    mkdir -p /etc/gtk-3.0 && \
    printf '%s\n' \
      '[Settings]' \
      "gtk-application-prefer-dark-theme=$dark" \
      "gtk-decoration-layout=$BUTTON_LAYOUT" \
      > /etc/gtk-3.0/settings.ini

# Language of the apps and their dialogs. C.UTF-8 means English; anything else is generated here.
ARG LOCALE=C.UTF-8
RUN if [ "$LOCALE" != C.UTF-8 ]; then \
      if ! [[ "$LOCALE" =~ ^[A-Za-z]+(_[A-Za-z]+)?\.UTF-8(@[a-z]+)?$ ]]; then \
        echo "invalid LOCALE: $LOCALE" >&2; exit 1; \
      fi; \
      apt-get update && apt-get install -y --no-install-recommends locales && \
      rm -rf /var/lib/apt/lists/* && \
      # Debian lists e.g. "de_DE.UTF-8 UTF-8", but "sr_RS UTF-8" and "ca_ES@valencia UTF-8"
      entry="" && \
      for c in "$LOCALE UTF-8" "${LOCALE/.UTF-8/} UTF-8"; do \
        if grep -qxF "# $c" /etc/locale.gen; then entry="$c"; break; fi; \
      done && \
      if [ -z "$entry" ]; then echo "LOCALE $LOCALE isn't available in Debian" >&2; exit 1; fi && \
      awk -v e="# $entry" '$0 == e {print substr($0, 3); next} {print}' /etc/locale.gen > /etc/locale.gen.new && \
      mv /etc/locale.gen.new /etc/locale.gen && \
      locale-gen; \
    fi
ENV LANG=${LOCALE}

# GTK 4 file chooser: Electron apps open it through xdg-desktop-portal, whose "gtk" backend
# only does GTK 3, and the apps themselves link GTK 3 (--gtk-version=4 has no effect).
# Nautilus ships its own FileChooser backend, so it is registered here directly.
# xdg-desktop-portal-gnome would not work: it needs GNOME Shell on the same D-Bus.
# The D-Bus service below (it takes precedence over the packaged one) turns portals off
# INSIDE Nautilus, otherwise the portal and Nautilus wait for each other at startup.
RUN mkdir -p /usr/share/xdg-desktop-portal/portals /etc/xdg-desktop-portal /usr/local/share/dbus-1/services && \
    printf '%s\n' \
      '[portal]' \
      'DBusName=org.gnome.Nautilus' \
      'Interfaces=org.freedesktop.impl.portal.FileChooser;' \
      > /usr/share/xdg-desktop-portal/portals/nautilus.portal && \
    printf '%s\n' \
      '[preferred]' \
      'default=gtk' \
      'org.freedesktop.impl.portal.FileChooser=nautilus' \
      'org.freedesktop.impl.portal.Secret=gnome-keyring' \
      > /etc/xdg-desktop-portal/gnome-portals.conf && \
    printf '%s\n' \
      '[D-BUS Service]' \
      'Name=org.gnome.Nautilus' \
      'Exec=/usr/bin/env GDK_DEBUG=no-portals ADW_DISABLE_PORTAL=1 /usr/bin/nautilus --gapplication-service' \
      > /usr/local/share/dbus-1/services/org.gnome.Nautilus.service

# uv/uvx (Python projects; many MCP servers are started with uvx). Not in Debian, so it comes
# from PyPI, always the latest version. git-lfs is enabled system-wide (the home directory
# is only mounted at runtime). Debian calls fd "fdfind".
RUN pip3 install --no-cache-dir --target /opt/uv uv && \
    ln -s /opt/uv/bin/uv /opt/uv/bin/uvx /usr/local/bin/ && \
    uv --version && \
    git lfs install --system && \
    ln -s /usr/bin/fdfind /usr/local/bin/fd

# agent-sandbox-init:     entrypoint; Podman service for tests (optional), then the command
# agent-sandbox-start:    private D-Bus and keyring, then the agent's app ($SANDBOX_APP)
# agent-sandbox-selftest: run by install.sh to check the sandbox
# xdg-open:               hands links to the host browser through a pipe (http/https only)
COPY --chmod=755 agent-sandbox-init agent-sandbox-start agent-sandbox-selftest xdg-open /usr/local/bin/

# Unprivileged user with the host user's UID/GID, so files in the mounted folders belong to
# you on the host. It is called claudeuser for every agent: the project started with Claude,
# and apps store absolute paths (/home/claudeuser/...) that must keep working.
# nvm lives in /opt/nvm because the home directory is mounted from the host; it is loaded
# through /etc/bash.bashrc.
ARG USER_UID=1000
ARG USER_GID=1000
RUN if getent passwd "$USER_UID" >/dev/null; then \
      echo "UID $USER_UID is already taken in the image" >&2; exit 1; \
    fi && \
    if ! getent group "$USER_GID" >/dev/null; then groupadd -g "$USER_GID" claudeuser; fi && \
    useradd -m -u "$USER_UID" -g "$USER_GID" -s /bin/bash claudeuser && \
    install -d -o claudeuser -g "$USER_GID" /opt/nvm && \
    printf '%s\n' '' '# nvm (agent-sandbox)' 'export NVM_DIR=/opt/nvm' \
      '[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"' >> /etc/bash.bashrc
USER claudeuser

# nvm + Node.js 26.10 (latest 26.10.x patch). Node 25+ needs libatomic1 (installed above).
# corepack (pnpm, yarn) is no longer bundled with Node 25+ and comes from npm. It downloads
# the version a project asks for (package.json: packageManager) without prompting, which
# would otherwise make an agent hang.
ARG NVM_VERSION=v0.40.8
ARG NODE_VERSION=26.10
ENV NVM_DIR=/opt/nvm \
    NVM_SYMLINK_CURRENT=true \
    COREPACK_ENABLE_DOWNLOAD_PROMPT=0
RUN curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh" | PROFILE=/dev/null bash && \
    . "$NVM_DIR/nvm.sh" && \
    nvm install "$NODE_VERSION" && \
    nvm alias default "$NODE_VERSION" && \
    npm install -g corepack && \
    corepack enable && \
    "$NVM_DIR/current/bin/node" --version && "$NVM_DIR/current/bin/npm" --version && \
    ls "$NVM_DIR/current/bin/pnpm" "$NVM_DIR/current/bin/yarn"
ENV PATH="$NVM_DIR/current/bin:$PATH"

# Optional packages chosen in install.sh. They come last, so changing them only rebuilds this.
#   INSTALL_CHROMIUM: browser for tests (ng test/Karma, Playwright, Puppeteer). Its sandbox
#     works when install.sh's seccomp profile is active; otherwise /etc/chromium.d/, which
#     Debian's /usr/bin/chromium reads, adds --no-sandbox. CHROME_BIN tells Karma and other
#     test runners where it is.
#   INSTALL_PODMAN: Podman for the agent's own containers (tests with databases, image builds).
#     The app talks to a service that agent-sandbox-init starts, see there. /etc/subuid gives
#     it the container's IDs 1-65535 without root's 0 and the sandbox user's own; newuidmap
#     needs no setuid bit, it gets its capability from the service.
#   EXTRA_PACKAGES: any Debian packages, separated by spaces.
ARG INSTALL_CHROMIUM=no
ARG INSTALL_PODMAN=no
ARG EXTRA_PACKAGES=""
USER root
COPY containers.conf /usr/local/share/agent-sandbox/containers.conf
RUN packages="$EXTRA_PACKAGES"; \
    case "$INSTALL_CHROMIUM" in \
      yes) packages="chromium $packages" ;; \
      no) ;; \
      *) echo "INSTALL_CHROMIUM must be yes or no" >&2; exit 1 ;; \
    esac; \
    case "$INSTALL_PODMAN" in \
      yes) packages="podman podman-docker podman-compose crun netavark aardvark-dns passt uidmap iptables nftables $packages" ;; \
      no) ;; \
      *) echo "INSTALL_PODMAN must be yes or no" >&2; exit 1 ;; \
    esac; \
    if [ -n "${packages// /}" ]; then \
      if ! [[ "$packages" =~ ^[a-z0-9.+\ -]+$ ]]; then echo "EXTRA_PACKAGES: invalid characters" >&2; exit 1; fi; \
      apt-get update && \
      apt-get install -y --no-install-recommends $packages && \
      rm -rf /var/lib/apt/lists/*; \
    fi && \
    if [ "$INSTALL_CHROMIUM" = yes ]; then \
      printf '%s\n' "# agent-sandbox: without a chroot in a user namespace Chromium's sandbox can't start" \
        'if ! unshare -Urpn --fork chroot / true 2>/dev/null; then' \
        '  export CHROMIUM_FLAGS="$CHROMIUM_FLAGS --no-sandbox"' \
        'fi' > /etc/chromium.d/agent-sandbox; \
    fi && \
    if [ "$INSTALL_PODMAN" = yes ]; then \
      chmod u-s /usr/bin/newuidmap /usr/bin/newgidmap && \
      ranges() { \
        if [ "$1" -gt 1 ] && [ "$1" -lt 65535 ]; then \
          printf 'claudeuser:%s\n' "1:$(($1 - 1))" "$(($1 + 1)):$((65535 - $1))"; \
        else \
          echo claudeuser:1:65534; \
        fi; \
      } && \
      ranges "$(id -u claudeuser)" > /etc/subuid && \
      ranges "$(id -g claudeuser)" > /etc/subgid && \
      install -Dm644 /usr/local/share/agent-sandbox/containers.conf /etc/containers/containers.conf && \
      mkdir -p /etc/containers/registries.conf.d && \
      echo 'unqualified-search-registries = ["docker.io"]' > /etc/containers/registries.conf.d/agent-sandbox.conf && \
      touch /etc/containers/nodocker; \
    fi
# CHROME_BIN: for test runners. SANDBOX_CHECK_URL: what the self test fetches to see whether
# the internet is reachable (the agents set their own).
ENV CHROME_BIN=/usr/bin/chromium \
    SANDBOX_CHECK_URL=https://deb.debian.org/debian/
USER claudeuser

WORKDIR /home/claudeuser/workspace
# Absolute path: PATH starts with /opt/nvm, which the agent can write to
ENTRYPOINT ["/usr/local/bin/agent-sandbox-init"]
CMD ["agent-sandbox-start"]
