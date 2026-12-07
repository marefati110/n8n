# syntax=docker/dockerfile:1.5

###############################
# 1) Builder – compile n8n   #
###############################
ARG NODE_VERSION=26.13.0

FROM node:${NODE_VERSION}-trixie-slim AS builder

WORKDIR /src

# Build toolchain + git (needed by pnpm/prepare) + CA certs for registry HTTPS
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    make \
    g++ \
    pkgconf \
    libssl-dev \
    libsasl2-dev \
    zlib1g-dev \
    libzstd-dev \
    liblz4-dev \
    git \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Use the pnpm version from package.json.
RUN npm install --global pnpm@12.4.2

COPY . /src

# DOCKER_BUILD=true skips lefthook install in scripts/prepare.mjs
RUN --mount=type=cache,id=pnpm-store,target=/root/.local/share/pnpm/store \
    CI=true DOCKER_BUILD=true pnpm install --frozen-lockfile --trust-lockfile

# Build n8n and its workspace dependencies in dependency order.
RUN --mount=type=cache,id=pnpm-store,target=/root/.local/share/pnpm/store \
    DOCKER_BUILD=true pnpm build --filter=n8n...

# Deploy pruned production bundle into ./compiled
RUN --mount=type=cache,id=pnpm-store,target=/root/.local/share/pnpm/store \
    DOCKER_BUILD=true CI=true node scripts/docker-deploy-n8n.mjs

# Rebuild native modules for the runtime libc
RUN set -eu; \
    node_gyp=/usr/local/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js; \
    cd /src/compiled/node_modules/sqlite3; \
    node "$node_gyp" rebuild --release; \
    cd /src/compiled/node_modules/isolated-vm; \
    rm -rf prebuilds; \
    node "$node_gyp" rebuild --release -j 2

# Node 26 has no prebuilt Kafka binding for this package version.
RUN set -eu; \
    cd /src/compiled/node_modules/.pnpm/@confluentinc+kafka-javascript@*/node_modules/@confluentinc/kafka-javascript; \
    CKJS_LINKING=dynamic node /usr/local/lib/node_modules/npm/node_modules/node-gyp/bin/node-gyp.js rebuild --release

# The production bundle omits optional packages. Add the Debian image bindings.
RUN set -eu; \
    arch="$(node -p process.arch)"; \
    for pkg in canvas image; do \
        cd /src/compiled/node_modules/.pnpm/@napi-rs+"$pkg"@*/node_modules/@napi-rs/"$pkg"; \
        version="$(node -p "require('./package.json').version")"; \
        npm pack --silent --pack-destination /tmp "@napi-rs/$pkg-linux-$arch-gnu@$version"; \
        tar -xzf "/tmp/napi-rs-$pkg-linux-$arch-gnu-$version.tgz" --strip-components=1 --wildcards 'package/*.node'; \
    done

###############################
# 2) Runtime                  #
###############################
FROM node:${NODE_VERSION}-trixie-slim

ENV NODE_ENV=production \
    N8N_RELEASE_TYPE=stable \
    N8N_DIAGNOSTICS_ENABLED=false \
    GENERIC_TIMEZONE=Asia/Tehran \
    TZ=Asia/Tehran

# Chromium + runtime deps (Debian/trixie)
RUN apt-get update && apt-get install -y --no-install-recommends \
    chromium \
    libnss3 \
    libfreetype6 \
    libharfbuzz0b \
    libssl3t64 \
    libsasl2-2 \
    zlib1g \
    libzstd1 \
    liblz4-1 \
    ca-certificates \
    fonts-freefont-ttf \
    tini \
    gosu \
    git \
    openssh-client \
    graphicsmagick \
    && rm -rf /var/lib/apt/lists/*

ENV PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=true \
    NODE_FUNCTION_ALLOW_EXTERNAL=* \
    NODE_PATH=/home/node/.n8n/custom/node_modules

WORKDIR /home/node

# Deployed production bundle (all workspace deps resolved correctly)
COPY --from=builder /src/compiled /usr/local/lib/node_modules/n8n

# Install external community nodes and modules
RUN mkdir -p /home/node/.n8n/custom && \
    cd /home/node/.n8n/custom && \
    npm init -y && \
    npm install n8n-nodes-text-manipulation n8n-nodes-globals n8n-nodes-document-generator n8n-nodes-puppeteer-extended moment-jalaali

COPY docker/images/n8n/docker-entrypoint.sh /docker-entrypoint.sh
RUN chmod +x /docker-entrypoint.sh && \
    ln -sf /usr/local/lib/node_modules/n8n/bin/n8n /usr/local/bin/n8n && \
    mkdir -p /home/node/.n8n && \
    chown -R node:node /home/node && \
    rm -rf /root/.npm /tmp/*

EXPOSE 5678

USER node
ENTRYPOINT ["tini", "--", "/docker-entrypoint.sh"]
