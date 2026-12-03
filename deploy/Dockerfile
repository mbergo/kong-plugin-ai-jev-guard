# Kong Gateway 3.9 OSS with the ai-jev-guard plugin installed via LuaRocks.
#
# Build from the repository root:
#   docker build -f deploy/Dockerfile -t kong-ai-jev-guard:0.1.0 .
#
# The same image works for DB-less, DB-backed, Kong Ingress Controller
# (as the proxy image) and Konnect hybrid data planes.
ARG KONG_IMAGE=kong:3.9
FROM ${KONG_IMAGE}

USER root

WORKDIR /tmp/ai-jev-guard
COPY kong-plugin-ai-jev-guard-0.1.0-1.rockspec ./
COPY kong/plugins/ai-jev-guard ./kong/plugins/ai-jev-guard
COPY kong/plugins/ai-jev-guard-response ./kong/plugins/ai-jev-guard-response

# Install from the local working tree (`luarocks make` builds the rockspec
# in the current directory; no network fetch, the git source URL is unused).
RUN luarocks make kong-plugin-ai-jev-guard-0.1.0-1.rockspec \
 && rm -rf /tmp/ai-jev-guard

WORKDIR /
USER kong

ENV KONG_PLUGINS=bundled,ai-jev-guard,ai-jev-guard-response
