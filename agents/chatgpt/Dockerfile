# ChatGPT Desktop (with Codex) on top of the shared base image (base/Dockerfile). Built by
# install.sh. "chatgpt" is the name of OpenAI's package and program.
ARG BASE_IMAGE=localhost/agent-sandbox-base:latest
FROM ${BASE_IMAGE}

# install.sh passes the date: the first build of each day fetches the newest version
ARG BUILD_DATE=unset

# OpenAI's official apt repository
# Source: https://learn.chatgpt.com/codex/linux/linux-app, address from the package itself
#
# OpenAI publishes the repository key inside the package and next to each Arch release, but at
# no lasting address. So the key is part of this project; apt accepts nothing else. Its
# fingerprint is the one in OpenAI's install-arch.sh:
#   3BFA0E4AE8B8CC16A2D9BA684A3B4A566C4660E4
# If OpenAI changes the key, the build stops until openai-chatgpt.asc is replaced.
#
# The sources file has the name the package would use for its own; the package leaves an
# existing one alone.
USER root
COPY --chmod=644 openai-chatgpt.asc /usr/share/keyrings/openai-chatgpt.asc
RUN printf '%s\n' \
      'Types: deb' \
      'URIs: https://persistent.oaistatic.com/codex-app-prod/linux/deb' \
      'Suites: stable' \
      'Components: main' \
      "Architectures: $(dpkg --print-architecture)" \
      'Signed-By: /usr/share/keyrings/openai-chatgpt.asc' \
      > /etc/apt/sources.list.d/chatgpt.sources && \
    apt-get update && \
    apt-get install -y --no-install-recommends chatgpt && \
    rm -rf /var/lib/apt/lists/* && \
    [ -x /usr/bin/chatgpt ]
USER claudeuser

# SANDBOX_APP: what agent-sandbox-start runs and the launcher hands links to
ENV SANDBOX_APP=chatgpt \
    SANDBOX_CHECK_URL=https://persistent.oaistatic.com/codex-app-prod/linux/deb/dists/stable/InRelease
