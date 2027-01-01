# OpenCode Desktop on top of the shared base image (base/Dockerfile). Built by install.sh.
ARG BASE_IMAGE=localhost/agent-sandbox-base:latest
FROM ${BASE_IMAGE}

# install.sh passes the date: the first build of each day fetches the newest version
ARG BUILD_DATE=unset

# From OpenCode's GitHub releases, checked against its SHA-256 (see the script)
USER root
COPY --chmod=755 install-opencode-desktop /usr/local/sbin/
RUN install-opencode-desktop
USER claudeuser

# SANDBOX_APP: what agent-sandbox-start runs and the launcher hands links to
# SANDBOX_APP_SOCKET: not an Electron app; a second start reaches the running one through this
# socket in XDG_RUNTIME_DIR
ENV SANDBOX_APP=opencode \
    SANDBOX_APP_SOCKET=rune-instance-*.sock \
    SANDBOX_CHECK_URL=https://opencode.ai/
