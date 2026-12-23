# Claude Desktop on top of the shared base image (base/Dockerfile). Built by install.sh.
# "claude-desktop" is the name of Anthropic's package and program.
ARG BASE_IMAGE=localhost/agent-sandbox-base:latest
FROM ${BASE_IMAGE}

# install.sh passes the date: the first build of each day fetches the newest version
ARG BUILD_DATE=unset

# Anthropic's official apt repository and claude-desktop
# Source: https://code.claude.com/docs/en/desktop-linux
USER root
ARG CLAUDE_KEY_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
RUN curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc \
        https://downloads.claude.ai/claude-desktop/key.asc && \
    # abort unless the file holds exactly Anthropic's key
    [ "$(gpg --show-keys --with-colons /usr/share/keyrings/claude-desktop-archive-keyring.asc \
          | awk -F: '$1=="pub"{getline; print $10}')" = "$CLAUDE_KEY_FPR" ] && \
    echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
        > /etc/apt/sources.list.d/claude-desktop.list && \
    apt-get update && \
    # without recommends: skips QEMU/UEFI firmware (only needed for Cowork)
    apt-get install -y --no-install-recommends claude-desktop && \
    rm -rf /var/lib/apt/lists/*
USER claudeuser

# SANDBOX_APP: what agent-sandbox-start runs and the launcher hands links to
ENV SANDBOX_APP=claude-desktop \
    SANDBOX_CHECK_URL=https://downloads.claude.ai/claude-desktop/key.asc
