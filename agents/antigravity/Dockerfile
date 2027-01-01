# Google Antigravity (the desktop app, not the IDE) on top of the shared base image
# (base/Dockerfile). Built by install.sh. "antigravity-app" is the name of Google's package and
# program.
ARG BASE_IMAGE=localhost/agent-sandbox-base:latest
FROM ${BASE_IMAGE}

# install.sh passes the date: the first build of each day fetches the newest version
ARG BUILD_DATE=unset

# Google's official apt repository
# Source: https://antigravity.google/download?os=linux
# The key signs every repository on Google's Artifact Registry, so the address matters as well.
# The package brings its own sources file and key; the one written here is only for this step.
USER root
ARG ANTIGRAVITY_KEY_FPR=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
RUN curl -fsSLo /usr/share/keyrings/google-artifact-registry.asc \
        https://us-central1-apt.pkg.dev/doc/repo-signing-key.gpg && \
    # abort unless the file holds exactly this key
    [ "$(gpg --show-keys --with-colons /usr/share/keyrings/google-artifact-registry.asc \
          | awk -F: '$1=="pub"{getline; print $10}')" = "$ANTIGRAVITY_KEY_FPR" ] && \
    echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/google-artifact-registry.asc] https://us-central1-apt.pkg.dev/projects/antigravity-auto-updater-dev/ antigravity-app-debian main" \
        > /etc/apt/sources.list.d/agent-sandbox-antigravity.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends antigravity-app && \
    rm -rf /var/lib/apt/lists/* /etc/apt/sources.list.d/agent-sandbox-antigravity.list && \
    [ -x /usr/bin/antigravity-app ]
USER claudeuser

# SANDBOX_APP: what agent-sandbox-start runs and the launcher hands links to
ENV SANDBOX_APP=antigravity-app \
    SANDBOX_CHECK_URL=https://antigravity.google/
