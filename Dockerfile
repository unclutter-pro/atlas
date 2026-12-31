# ============================================================
# Stage 1: Compile trigger-runner to a native Bun binary
# ============================================================
FROM oven/bun:1.5.0 AS trigger-builder

RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Copy package files and install dependencies
COPY app/triggers/package.json app/triggers/bun.lock* ./
RUN bun install --frozen-lockfile

# Copy source files: trigger-runner + lib imports (config.ts, db.ts, timezone.ts,
# zoned-time.ts, trigger-socket.ts for socket/lock paths, web-ui-notify.ts for chat pings,
# harness/ for session storage and backend selection)
COPY app/triggers/trigger-runner.ts app/triggers/background-tasks.ts ./triggers/
COPY app/triggers/harness/ ./triggers/harness/
COPY app/lib/harness.ts ./lib/
COPY app/lib/harness/ ./lib/harness/
COPY app/lib/config.ts ./lib/
COPY app/lib/db.ts ./lib/
COPY app/lib/timezone.ts ./lib/
COPY app/lib/zoned-time.ts ./lib/
COPY app/lib/trigger-socket.ts ./lib/
COPY app/lib/web-ui-notify.ts ./lib/

# Compile to native binary (auto-detect architecture)
RUN ARCH=$(uname -m) && \
  if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then BUN_TARGET="bun-linux-arm64"; \
  else BUN_TARGET="bun-linux-x64"; fi && \
  cd triggers && \
  bun build --compile --target=${BUN_TARGET} trigger-runner.ts --outfile trigger-runner

# ============================================================
# Stage 2: Compile web-ui (Bun.serve + bundled React frontend) to a native binary
# ============================================================
FROM oven/bun:1.5.0 AS web-ui-builder

WORKDIR /build

# web-ui imports ../lib/*, which resolves js-yaml from lib/node_modules
COPY app/lib/package.json app/lib/bun.lock* ./lib/
RUN cd lib && bun install --frozen-lockfile
COPY app/web-ui/package.json app/web-ui/bun.lock* ./web-ui/
RUN cd web-ui && bun install --frozen-lockfile

COPY app/lib/*.ts ./lib/
COPY app/lib/harness/ ./lib/harness/
COPY app/web-ui/ ./web-ui/

RUN ARCH=$(uname -m) && \
  if [ "$ARCH" = "aarch64" ] || [ "$ARCH" = "arm64" ]; then BUN_TARGET="bun-linux-arm64"; \
  else BUN_TARGET="bun-linux-x64"; fi && \
  cd web-ui && \
  bun run build --target=${BUN_TARGET}

# ============================================================
# Stage 3: Main application image
# ============================================================
FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
ENV TZ=Europe/Berlin

# ---- Single mega-install layer ----
RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
  curl wget git jq ripgrep file xxd \
  supervisor \
  nginx \
  sqlite3 \
  python3 python3-pip python3-venv python-is-python3 \
  openssh-client \
  ca-certificates \
  unzip xz-utils sudo \
  ffmpeg \
  pandoc libreoffice imagemagick poppler-utils \
  gnupg build-essential procps \
  # --- Headless Chrome runtime libs (required by agent-browser's bundled Chrome on x86_64) ---
  libatk1.0-0t64 libatk-bridge2.0-0t64 libatspi2.0-0t64 \
  libxcomposite1 libxdamage1 libxkbcommon0 \
  libnss3 libdrm2 libgbm1 libasound2t64 libcups2t64 \
  libpango-1.0-0 libcairo2 \
  # --- Fonts for PDF generation (pdf skill / Typst pipeline).
  # fonts-crimson-pro intentionally NOT here — package doesn't exist in noble;
  # Crimson Pro is fetched directly from Google Fonts a few lines below. ---
  fonts-liberation fonts-dejavu \
  fonts-inter fonts-ibm-plex fonts-jetbrains-mono \
  fonts-noto fonts-noto-cjk \
  fonts-ubuntu \
  fontconfig \
  && rm -rf /var/lib/apt/lists/* \
  # --- Create non-root user ---
  && useradd -m -s /bin/bash -G sudo agent \
  && echo "agent ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/agent \
  # --- Node.js 24 (LTS) ---
  && curl -fsSL https://deb.nodesource.com/setup_24.x | bash - \
  && apt-get install -y nodejs \
  && npm install -g npm@12 \
  && rm -rf /var/lib/apt/lists/* \
  # --- Bun ---
  && ARCH=$(dpkg --print-architecture) \
  && if [ "$ARCH" = "arm64" ]; then BUN_ARCH="aarch64"; else BUN_ARCH="x64"; fi \
  && curl -fsSL "https://github.com/oven-sh/bun/releases/download/bun-v1.5.0/bun-linux-${BUN_ARCH}.zip" -o /tmp/bun.zip \
  && unzip -o /tmp/bun.zip -d /tmp/bun-extract \
  && mv /tmp/bun-extract/*/bun /usr/local/bin/bun \
  && chmod +x /usr/local/bin/bun \
  && ln -sf /usr/local/bin/bun /usr/local/bin/bunx \
  && rm -rf /tmp/bun.zip /tmp/bun-extract \
  # --- Supercronic ---
  && SUPERCRONIC_URL="https://github.com/aptible/supercronic/releases/download/v0.2.52/supercronic-linux-${ARCH}" \
  && curl -fsSL "$SUPERCRONIC_URL" -o /usr/local/bin/supercronic \
  && chmod +x /usr/local/bin/supercronic \
  # --- Typst ---
  && TYPST_VERSION="0.15.1" \
  && if [ "$ARCH" = "arm64" ]; then TYPST_ARCH="aarch64"; else TYPST_ARCH="x86_64"; fi \
  && curl -fsSL "https://github.com/typst/typst/releases/download/v${TYPST_VERSION}/typst-${TYPST_ARCH}-unknown-linux-musl.tar.xz" \
  | tar -xJ --strip-components=1 -C /usr/local/bin "typst-${TYPST_ARCH}-unknown-linux-musl/typst" \
  && chmod +x /usr/local/bin/typst \
  # --- npm globals ---
  && npm install -g --allow-scripts=agent-browser agent-browser@0.45.1 docx@9.23.0 \
  # Install chrome (for arm64 no native install is possible)
  && if [ "$ARCH" = "arm64" ]; \
  # Install for add-apt-repository (only ARM64)
  then wget https://launchpad.net/~xtradeb/+archive/ubuntu/apps/+files/xtradeb-apt-source_0.6_all.deb \
  && apt install ./xtradeb-apt-source_0.6_all.deb \
  && rm ./xtradeb-apt-source_0.6_all.deb \
  && apt-get install -y chromium chromium-driver \
  && rm -rf /var/lib/apt/lists/*; \
  else agent-browser install; fi \
  && ln -sf "$(which agent-browser)" /usr/local/bin/browser \
  && npm cache clean --force \
  # --- Python packages (messaging addons + office skills: defusedxml/lxml power docx/pptx/xlsx unpack·pack·validate;
  # pypdf[crypto] covers PDF form filling and AES encryption in the pdf skill) ---
  && pip install --break-system-packages pyyaml html2text factur-x lxml defusedxml openpyxl pandas pillow pdf2image pdfplumber "pypdf[crypto]==7.4.2" \
  # --- Claude Code CLI ---
  && npm install -g --allow-scripts=@anthropic-ai/claude-code @anthropic-ai/claude-code@2.1.358 \
  && claude --version \
  # --- LiteParse CLI (OCR on Client) ---
  && npm i -g @llamaindex/liteparse@2.26.0 \
  # --- RTK (Rust Token Killer) — CLI proxy for 60-90% token savings ---
  && RTK_VERSION="0.38.0" \
  && if [ "$ARCH" = "arm64" ]; then RTK_ARCH="aarch64-unknown-linux-gnu"; else RTK_ARCH="x86_64-unknown-linux-musl"; fi \
  && curl -fsSL "https://github.com/rtk-ai/rtk/releases/download/v${RTK_VERSION}/rtk-${RTK_ARCH}.tar.gz" \
  | tar -xz -C /usr/local/bin rtk \
  && chmod +x /usr/local/bin/rtk \
  # --- Homebrew — installed directly into agent home dir for persistence.
  # Pinned to a release tag: brew dropped support for installing off the
  # master branch tarball. ---
  && HOMEBREW_VERSION="7.0.24" \
  && mkdir -p /home/agent/.homebrew \
  && curl -fsSL "https://github.com/Homebrew/brew/archive/refs/tags/${HOMEBREW_VERSION}.tar.gz" \
  | tar xz --strip-components 1 -C /home/agent/.homebrew \
  && /home/agent/.homebrew/bin/brew --version

# --- Google Fonts — curated set for the pdf skill / Typst pipeline.
# Variable .ttf cuts of families that aren't packaged in Ubuntu noble
# (Crimson Pro, Lora, Merriweather, EB Garamond, Playfair Display,
# Source Serif 4, Manrope, Work Sans, Fira Code). Owns its own layer so
# adding/removing fonts doesn't bust the apt-install cache. ---
COPY scripts/install-google-fonts.sh /tmp/install-google-fonts.sh
RUN bash /tmp/install-google-fonts.sh && rm /tmp/install-google-fonts.sh

ENV PATH="/home/agent/.homebrew/bin:/atlas/app/bin:/home/agent/bin:${PATH}"
ENV HOME=/home/agent
ENV HOMEBREW_NO_AUTO_UPDATE=1
ENV HOMEBREW_NO_ANALYTICS=1
ENV NODE_PATH="/usr/lib/node_modules"

# Create directory structure
# /home/agent — agent-owned workspace (mounted as volume)
# /atlas/app  — system code, root-owned (agent has read+execute only)
# /atlas/logs — root:agent, group-writable (agent can write but not tamper)
RUN mkdir -p /atlas/app /atlas/logs \
  /home/agent/memory/projects \
  /home/agent/memory/journal \
  /home/agent/.index \
  /home/agent/projects \
  /home/agent/mcps \
  /home/agent/triggers \
  /home/agent/secrets \
  /home/agent/helpers \
  && chown -R agent:agent /home/agent \
  && chown -R root:agent /atlas/logs && chmod -R 775 /atlas/logs

# Copy application code (root-owned — agent should not modify system code)
COPY app/ /atlas/app/

# Install default skills and agents as system-level policy (SDK reads /etc/claude-code/.claude/...)
COPY app/defaults/skills/ /etc/claude-code/.claude/skills/
COPY app/defaults/skill-support/ /etc/claude-code/.claude/skill-support/
# Office skills share one helper package. The links are created here instead of
# being committed, because symlinked directories break some git-based file trees.
RUN for skill in docx pptx xlsx; do \
      ln -sfn ../../../skill-support/office /etc/claude-code/.claude/skills/$skill/scripts/office; \
    done
COPY app/defaults/agents/ /etc/claude-code/.claude/agents/
COPY .claude/settings.json /atlas/app/.claude/settings.json
COPY supervisord.conf /etc/supervisor/conf.d/atlas.conf
# Rendered from app/nginx.conf.template by entrypoint.sh on every start
# (listen address depends on $ATLAS_LISTEN_ADDR) — placeholder content only,
# so the symlink below has a target before the first render.
RUN touch /etc/nginx/sites-available/atlas

# Copy compiled trigger-runner native binary from build stage
COPY --from=trigger-builder /build/triggers/trigger-runner /atlas/app/triggers/trigger-runner

# Copy compiled web-ui native binary (server + bundled React frontend)
COPY --from=web-ui-builder /build/web-ui/web-ui /atlas/app/web-ui/web-ui

# Set permissions, install bun deps, configure nginx/supervisor (single layer)
RUN chmod +x /atlas/app/entrypoint.sh \
  && chmod +x /atlas/app/init.sh \
  && chmod +x /atlas/app/triggers/harness/claude/hooks/*.sh /atlas/app/triggers/lifecycle/*.sh \
  && chmod +x /atlas/app/triggers/cron/*.sh \
  && chmod +x /atlas/app/triggers/trigger-runner \
  && chmod +x /atlas/app/web-ui/web-ui \
  && chmod +x /atlas/app/bin/* \
  && cd /atlas/app/lib && bun install \
  && cd /atlas/app/triggers && bun install \
  && cd /atlas/app/integrations/whatsapp && bun install \
  # Drop bun's install cache — runtime reads node_modules directly, the
  # cache is only consumed during `bun install` at build time. Removing
  # it shaves ~600 MB off the image AND deletes the root-owned files
  # under /home/agent/.bun/install/cache/ that would otherwise force the
  # entrypoint chown to require CAP_CHOWN at container start.
  && rm -rf /home/agent/.bun/install/cache \
  # Re-chown $HOME — the bun installs above ran as root (USER agent
  # comes later in this Dockerfile) so any files they wrote into
  # /home/agent (lockfiles, leftover state) are root-owned. Fixing
  # ownership here lets the entrypoint chown become a no-op and the
  # container start cleanly without any CAP_CHOWN / CAP_FOWNER caps.
  && chown -R agent:agent /home/agent \
  && ln -sf /etc/nginx/sites-available/atlas /etc/nginx/sites-enabled/atlas \
  && rm -f /etc/nginx/sites-enabled/default \
  && mkdir -p /var/log/nginx /var/lib/nginx/body \
  && chown -R root:agent /var/log/nginx /var/lib/nginx \
  && chmod -R 775 /var/log/nginx /var/lib/nginx \
  # entrypoint.sh (runs as agent) rewrites this file from the template on
  # every start, same ownership pattern as /var/log/nginx and /var/lib/nginx
  # above.
  && chown root:agent /etc/nginx/sites-available/atlas \
  && chmod 664 /etc/nginx/sites-available/atlas \
  && chown -R root:agent /etc/supervisor && chmod -R 775 /etc/supervisor \
  && sed -i 's|pid /run/nginx.pid;|pid /tmp/nginx.pid;|' /etc/nginx/nginx.conf \
  && ln -sf /etc/supervisor/conf.d/atlas.conf /etc/supervisor/supervisord.conf

WORKDIR /home/agent
EXPOSE 8080

# Run as non-root agent user. Homebrew handles package installs without root.
# sudo is available as fallback for Docker Compose (blocked in K8s by securityContext).
USER agent
ENTRYPOINT ["/atlas/app/entrypoint.sh"]
