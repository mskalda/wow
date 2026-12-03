# syntax=docker/dockerfile:1.7
#
# Multi-stage image build for the mskalda/wow stack
# (AzerothCore WotLK 3.3.5a, Playerbots fork + mod-playerbots + mod-ah-bot-plus).
#
# Derived from upstream apps/docker/Dockerfile (AzerothCore, GPL-2.0). Differences:
#   * base images pinned by tag + digest
#   * compile parallelism is configurable (BUILD_JOBS) so builds cannot starve a shared host
#   * runtime binaries are stripped by default (STRIP_BINARIES=0 keeps debug symbols)
#   * configuration is rendered from the image on every start; customisation is done with
#     AC_* environment variables or *_CONF_OVERRIDES (see docs/CONFIGURATION.md)
#   * the worldserver image ships the mod-playerbots SQL tree, which the module's own
#     database updater reads at runtime to create/upgrade acore_playerbots
#   * an "ops" image provides DB bootstrap, realm config, backups and account admin
#   * NO client-data download stage: game data must be extracted from the operator's own
#     client (see docs/CLIENT_SETUP.md); no Blizzard assets are ever baked into an image
#
# Build context: repository root.  Targets: authserver, worldserver, db-import, tools, ops.

ARG UBUNTU_IMAGE=ubuntu:noble-20261110@sha256:73b999393d07f2bf65a40373778a44dc9a6d54ad7718d29247d8ff9413c4d6a8
ARG MYSQL_IMAGE=mysql:8.4.11@sha256:0f51e63e537a1f176423fa03ef559aabe6fa4372a53160a44bc7e75da7d15364

###############################################################################
# base: OS + timezone
###############################################################################
FROM ${UBUNTU_IMAGE} AS base
ARG DEBIAN_FRONTEND=noninteractive
ENV TZ=Etc/UTC \
    LANG=C.UTF-8
RUN apt-get update \
 && apt-get install -y --no-install-recommends tzdata ca-certificates \
 && ln -snf /usr/share/zoneinfo/Etc/UTC /etc/localtime \
 && echo "Etc/UTC" > /etc/timezone \
 && rm -rf /var/lib/apt/lists/*

###############################################################################
# build: compile core + modules + tools (same toolchain as upstream: clang, Ninja)
###############################################################################
FROM base AS build
ARG DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential ccache libtool cmake-data ninja-build cmake clang binutils \
      git lsb-base curl unzip default-mysql-client openssl \
      default-libmysqlclient-dev libboost-all-dev libssl-dev libmysql++-dev \
      libreadline-dev zlib1g-dev libbz2-dev libncurses5-dev liblzma-dev \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /azerothcore
COPY CMakeLists.txt /azerothcore/CMakeLists.txt
COPY conf /azerothcore/conf
COPY deps /azerothcore/deps
COPY src /azerothcore/src
COPY modules /azerothcore/modules

# CTYPE: CMake build type. RelWithDebInfo matches upstream's Docker default.
ARG CTYPE=RelWithDebInfo
# BUILD_JOBS: parallel compile jobs. 0 = use nproc of the build machine.
# Keep this LOW (e.g. 2) if you ever compile on the shared production VPS.
ARG BUILD_JOBS=0
# STRIP_BINARIES: 1 = strip debug info from installed binaries (much smaller images).
ARG STRIP_BINARIES=1
ARG CMAKE_EXTRA_OPTIONS=""
# CCACHE_MAXSIZE: size limit of the compiler cache (BuildKit cache mount id "wow-ccache").
ARG CCACHE_MAXSIZE=2G

ENV CCACHE_DIR=/ccache \
    CCACHE_MAXSIZE=${CCACHE_MAXSIZE} \
    CCACHE_COMPRESS=1 \
    CCACHE_COMPRESSLEVEL=6 \
    CCACHE_COMPILERCHECK=content \
    CCACHE_BASEDIR=/azerothcore \
    CCACHE_NOHASHDIR=1 \
    CCACHE_SLOPPINESS=pch_defines,time_macros,include_file_mtime,include_file_ctime

WORKDIR /azerothcore/build

# The .git bind mount gives CMake's revision generator the commit hash without copying
# the repository history into any layer (same technique as upstream).
RUN --mount=type=cache,target=/ccache,id=wow-ccache,sharing=locked \
    --mount=type=bind,target=/azerothcore/.git,source=.git \
    set -eu; \
    git config --global --add safe.directory '*'; \
    jobs="${BUILD_JOBS}"; \
    case "$jobs" in ''|*[!0-9]*) jobs=0 ;; esac; \
    if [ "$jobs" -le 0 ]; then jobs="$(nproc 2>/dev/null || echo 0)"; fi; \
    case "$jobs" in ''|*[!0-9]*) jobs=2 ;; esac; \
    if [ "$jobs" -le 0 ]; then jobs=2; fi; \
    echo "==> Compiling with ${jobs} parallel job(s), build type ${CTYPE}"; \
    ccache --zero-stats >/dev/null 2>&1 || true; \
    cmake /azerothcore -G Ninja \
      -DCMAKE_INSTALL_PREFIX=/azerothcore/env/dist \
      -DAPPS_BUILD=all \
      -DTOOLS_BUILD=all \
      -DSCRIPTS=static \
      -DMODULES=static \
      -DWITH_WARNINGS=OFF \
      -DCMAKE_BUILD_TYPE="${CTYPE}" \
      -DCMAKE_C_COMPILER=clang \
      -DCMAKE_CXX_COMPILER=clang++ \
      -DCMAKE_C_COMPILER_LAUNCHER=ccache \
      -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
      -DBoost_USE_STATIC_LIBS=ON \
      ${CMAKE_EXTRA_OPTIONS}; \
    cmake --build . --config "${CTYPE}" -j "${jobs}"; \
    cmake --install . --config "${CTYPE}"; \
    ccache --show-stats || true; \
    if [ "${STRIP_BINARIES}" = "1" ]; then \
      for f in /azerothcore/env/dist/bin/*; do \
        if [ -f "$f" ] && head -c 4 "$f" | grep -q 'ELF'; then strip --strip-debug "$f"; fi; \
      done; \
    fi; \
    ls -la /azerothcore/env/dist/bin /azerothcore/env/dist/etc /azerothcore/env/dist/etc/modules

###############################################################################
# runtime: shared base for authserver / worldserver / db-import / tools
###############################################################################
FROM base AS runtime
ARG DEBIAN_FRONTEND=noninteractive
ARG USER_ID=1000
ARG GROUP_ID=1000
ARG DOCKER_USER=acore

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      libmysqlclient21 libreadline8 libicu74 libncurses6 \
      default-mysql-client tini adduser \
 && rm -rf /var/lib/apt/lists/*

# Ubuntu >= 23.04 ships a default "ubuntu" user with UID 1000; remove it (same as upstream).
RUN userdel --remove ubuntu 2>/dev/null || true \
 && addgroup --gid "${GROUP_ID}" "${DOCKER_USER}" \
 && adduser --disabled-password --gecos '' --uid "${USER_ID}" --gid "${GROUP_ID}" "${DOCKER_USER}" \
 && passwd -d "${DOCKER_USER}" \
 && mkdir -p /azerothcore/env/dist/bin /azerothcore/env/dist/etc /azerothcore/env/dist/logs \
             /azerothcore/env/dist/temp /azerothcore/env/dist/data /azerothcore/env/ref \
 && chown -R "${DOCKER_USER}:${DOCKER_USER}" /azerothcore

# Reference configuration (*.conf.dist). Rendered into env/dist/etc at every start.
COPY --from=build --chown=${USER_ID}:${GROUP_ID} /azerothcore/env/dist/etc/ /azerothcore/env/ref/etc/
COPY --chmod=0755 deploy/docker/runtime/wow-entrypoint.sh /usr/local/bin/wow-entrypoint
COPY --chmod=0755 deploy/docker/runtime/wow-console.sh    /usr/local/bin/wow-console

ENV PATH="/azerothcore/env/dist/bin:${PATH}" \
    AC_DATA_DIR=/azerothcore/env/dist/data \
    AC_LOGS_DIR=/azerothcore/env/dist/logs \
    AC_TEMP_DIR=/azerothcore/env/dist/temp \
    AC_DISABLE_INTERACTIVE=1

ARG WOW_REVISION=unknown
ARG WOW_VERSION=dev
ENV WOW_REVISION=${WOW_REVISION} \
    WOW_VERSION=${WOW_VERSION}

WORKDIR /azerothcore/env/dist
USER ${DOCKER_USER}
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/wow-entrypoint"]

###############################################################################
# authserver
###############################################################################
FROM runtime AS authserver
LABEL org.opencontainers.image.title="wow-authserver" \
      org.opencontainers.image.description="AzerothCore authserver (Playerbots fork)"
ENV ACORE_COMPONENT=authserver \
    AC_UPDATES_ENABLE_DATABASES=0
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/authserver /azerothcore/env/dist/bin/authserver
RUN wow-entrypoint --check-binaries authserver
EXPOSE 3724
CMD ["authserver"]

###############################################################################
# worldserver (core + mod-playerbots + mod-ah-bot-plus, statically linked)
###############################################################################
FROM runtime AS worldserver
LABEL org.opencontainers.image.title="wow-worldserver" \
      org.opencontainers.image.description="AzerothCore worldserver with mod-playerbots and mod-ah-bot-plus"
# Core DB migrations are run by the one-shot db-import service, not by the worldserver.
# (mod-playerbots manages acore_playerbots itself via Playerbots.Updates.EnableDatabases.)
ENV ACORE_COMPONENT=worldserver \
    AC_UPDATES_ENABLE_DATABASES=0
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/worldserver /azerothcore/env/dist/bin/worldserver
# mod-playerbots resolves its SQL relative to the compile-time source dir (/azerothcore).
COPY --chown=1000:1000 modules/mod-playerbots/data /azerothcore/modules/mod-playerbots/data
RUN wow-entrypoint --check-binaries worldserver \
 && test -d /azerothcore/modules/mod-playerbots/data/sql/playerbots/base \
 && test -f /azerothcore/env/ref/etc/modules/playerbots.conf.dist \
 && test -f /azerothcore/env/ref/etc/modules/mod_ahbot.conf.dist
EXPOSE 8085
CMD ["worldserver"]

###############################################################################
# db-import: creates/updates acore_auth, acore_world, acore_characters (+ module SQL)
###############################################################################
FROM runtime AS db-import
LABEL org.opencontainers.image.title="wow-db-import" \
      org.opencontainers.image.description="AzerothCore dbimport with core and module SQL"
ENV ACORE_COMPONENT=dbimport
COPY --chown=1000:1000 data /azerothcore/data
COPY --chown=1000:1000 modules /azerothcore/modules
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/dbimport /azerothcore/env/dist/bin/dbimport
RUN wow-entrypoint --check-binaries dbimport
CMD ["dbimport"]

###############################################################################
# tools: map/vmap/mmap extractors for preparing client data from YOUR OWN client
###############################################################################
FROM runtime AS tools
LABEL org.opencontainers.image.title="wow-tools" \
      org.opencontainers.image.description="AzerothCore client data extractors (no game data included)"
ENV ACORE_COMPONENT=tools
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/map_extractor   /azerothcore/env/dist/bin/map_extractor
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/vmap4_extractor /azerothcore/env/dist/bin/vmap4_extractor
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/vmap4_assembler /azerothcore/env/dist/bin/vmap4_assembler
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/mmaps_generator /azerothcore/env/dist/bin/mmaps_generator
COPY --from=build --chown=1000:1000 /azerothcore/env/dist/bin/mmaps-config.yaml /azerothcore/env/dist/bin/mmaps-config.yaml
COPY --chmod=0755 deploy/docker/tools/extract-client-data.sh /usr/local/bin/extract-client-data
RUN wow-entrypoint --check-binaries map_extractor vmap4_extractor vmap4_assembler mmaps_generator
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["extract-client-data", "--help"]

###############################################################################
# ops: bootstrap / realm config / data check / backups / account admin
# Built on the same MySQL image as the database so client and server versions match.
###############################################################################
FROM ${MYSQL_IMAGE} AS ops
LABEL org.opencontainers.image.title="wow-ops" \
      org.opencontainers.image.description="DB bootstrap, realm configuration, backups and admin tools"
RUN microdnf install -y python3 gzip tar findutils coreutils-single procps-ng util-linux \
 && microdnf clean all \
 && rm -rf /var/cache/yum /var/cache/dnf
COPY --chmod=0755 deploy/docker/ops/bin/ /opt/wow/bin/
COPY --chmod=0644 deploy/docker/ops/lib/ /opt/wow/lib/
ARG WOW_REVISION=unknown
ARG WOW_VERSION=dev
ENV PATH="/opt/wow/bin:${PATH}" \
    WOW_REVISION=${WOW_REVISION} \
    WOW_VERSION=${WOW_VERSION} \
    TZ=Etc/UTC
WORKDIR /opt/wow
ENTRYPOINT []
CMD ["wow-help"]
