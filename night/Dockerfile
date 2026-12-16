# Overnight swarm image. One container = one agent = one BeadHub identity.
# Build from the repo root: docker build -f night/Dockerfile -t night .
# Base images are pinned by digest. Tool archives are checked against scripts/tool-checksums.txt.
FROM node:22-bookworm-slim@sha256:bb1bfa8eeb0ecbb463fc52f1b689d147b73f53cc57ab6cf0d22eb27504e27070

ARG TARGETARCH

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash git curl ca-certificates make jq python3 coreutils openssl \
      iptables bind9-dnsutils util-linux dnsmasq-base \
 && rm -rf /var/lib/apt/lists/*

COPY --from=ghcr.io/astral-sh/uv@sha256:62f8c047d0a0e9ece6b53fc63df902585a67a47a7f318ddec4a37db586edc8e3 /uv /uvx /usr/local/bin/

COPY scripts/verify-tool.sh scripts/tool-checksums.txt /tmp/tooling/
RUN set -eux; arch="${TARGETARCH:-amd64}"; \
    mkdir -p /usr/libexec/night; \
    mv /usr/bin/git /usr/libexec/night/git; \
    /tmp/tooling/verify-tool.sh bd 1.3.4 linux "$arch" /usr/libexec/night; \
    /tmp/tooling/verify-tool.sh bdh 0.12.3 linux "$arch" /usr/libexec/night; \
    /tmp/tooling/verify-tool.sh gh 2.103.3 linux "$arch" /usr/libexec/night; \
    ln -s /usr/libexec/night/bd /usr/local/bin/bd; \
    curl -fsSL -o /tmp/claude-code-2.1.319.tgz \
      "https://registry.npmjs.org/@anthropic-ai/claude-code/-/claude-code-2.1.319.tgz"; \
    hex=$(awk '$1=="sha512" && $3=="claude-code-2.1.319.tgz" {print $2}' /tmp/tooling/tool-checksums.txt); \
    echo "$hex  /tmp/claude-code-2.1.319.tgz" | sha512sum -c -; \
    npm install -g /tmp/claude-code-2.1.319.tgz; \
    rm -rf /tmp/claude-code-2.1.319.tgz /tmp/tooling; \
    test -x /usr/libexec/night/bd && test -x /usr/libexec/night/bdh && test -x /usr/libexec/night/gh; \
    bd --version; /usr/libexec/night/gh --version; claude --version

# Claude Code refuses --dangerously-skip-permissions as root. The proxy user is the
# only uid allowed to open outside connections. The agent user has no capabilities.
RUN useradd -m -s /bin/bash agent \
 && useradd -r -s /usr/sbin/nologin proxy

COPY scripts/wrappers/git /usr/local/bin/git
COPY scripts/wrappers/gh /usr/local/bin/gh
COPY scripts/wrappers/bdh /usr/local/bin/bdh
COPY scripts/git-guard.sh scripts/command_guard.py scripts/protected-path.sh scripts/protected-paths.txt scripts/coord.sh scripts/coord_sync.py /opt/night/scripts/
COPY night/egress_proxy.py night/entrypoint.sh night/init-firewall.sh night/write-dnsmasq.sh \
     night/agent-env.sh night/loop.sh night/bootstrap.sh night/preflight.sh night/allowlist_ready.py \
     /opt/night/
COPY night/agents /opt/night/agents
COPY night/allowlists /opt/night/allowlists
COPY hooks /opt/night/trusted/hooks
COPY AGENTS.md CLAUDE.md GEMINI.md GROK.md CONVENTIONS.md devin.md CODEOWNERS Makefile /opt/night/trusted/
COPY policy /opt/night/trusted/policy
COPY night/NIGHT_PROMPT.md night/approved-beads.txt /opt/night/trusted/night/
COPY scripts/protected-paths.txt scripts/test.sh /opt/night/trusted/scripts/

RUN chmod 755 /usr/local/bin/git /usr/local/bin/gh /usr/local/bin/bdh \
      /opt/night/entrypoint.sh /opt/night/init-firewall.sh /opt/night/write-dnsmasq.sh \
      /opt/night/agent-env.sh /opt/night/loop.sh /opt/night/bootstrap.sh /opt/night/preflight.sh \
      /opt/night/agents/*.sh /opt/night/trusted/hooks/* /opt/night/scripts/git-guard.sh \
      /opt/night/scripts/protected-path.sh /opt/night/scripts/coord.sh \
 && chmod -R a+rX /opt/night \
 && chown -R root:root /opt/night \
 && chmod -R a-w /opt/night

ENV CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
ENTRYPOINT ["/opt/night/entrypoint.sh"]
