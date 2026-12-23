# Abacus AI Desktop on top of the shared base image (base/Dockerfile). Built by install.sh.
ARG BASE_IMAGE=localhost/agent-sandbox-base:latest
FROM ${BASE_IMAGE}

# install.sh passes the date: the first build of each day fetches the newest version
ARG BUILD_DATE=unset

# From Abacus's own update feed, checked against its size and SHA-512 (see the script)
USER root
COPY --chmod=755 install-abacus-desktop /usr/local/sbin/
RUN install-abacus-desktop
# Runs before each start of the app: closing the window shall end the app (see the script)
COPY --chmod=755 pre-start /usr/local/lib/agent-sandbox/pre-start
USER claudeuser

# SANDBOX_APP: what agent-sandbox-start runs and the launcher hands links to
ENV SANDBOX_APP=abacusai-desktop \
    SANDBOX_CHECK_URL=https://abacus.ai/
