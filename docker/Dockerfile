# syntax=docker/dockerfile:1
# DReader for PocketBook PB740, built from public sources only:
#   Debian 12, the official LDC 1.43.0 release and sources,
#   the PocketBook SDK B288 (github.com/pocketbook/SDK_6.3.0),
#   zlib, FreeType, HarfBuzz and libjpeg-turbo (tools/deps.sh).
#
# The ready package (see docker/build.sh):
#   docker build -f docker/Dockerfile --output type=local,dest=out/docker .
# The SDK image the ARM scripts and tests run in (PB740_SDK_IMAGE):
#   docker build -f docker/Dockerfile --target sdk -t dreader-sdk .
ARG DEBIAN_IMAGE=debian:12

# Downloads. The SDK, LDC and library sources are verified against a pinned
# commit or checksum; the Debian packages come from the Debian 12 archive.
FROM ${DEBIAN_IMAGE} AS fetch
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl git xz-utils; \
    rm -rf /var/lib/apt/lists/*
ARG SDK_REPOSITORY=https://github.com/pocketbook/SDK_6.3.0.git
ARG SDK_COMMIT=dd8de463733a2bc0d53d1214b64734586fac427e
COPY docker/sdk-files.txt /tmp/sdk-files.txt
RUN set -eux; \
    git init -q /tmp/sdk; \
    cd /tmp/sdk; \
    git remote add origin "$SDK_REPOSITORY"; \
    grep '^/' /tmp/sdk-files.txt | git sparse-checkout set --no-cone --stdin; \
    git fetch -q --depth 1 --filter=blob:none origin "$SDK_COMMIT"; \
    git -c advice.detachedHead=false checkout -q FETCH_HEAD; \
    test "$(git rev-parse HEAD)" = "$SDK_COMMIT"; \
    mv SDK-B288 /opt/pb740-sdk; \
    rm -rf /tmp/sdk; \
    # The compiler's host libraries, as in the SDK release.
    mkdir /opt/pb740-host-libs; \
    cd /opt/pb740-sdk/usr/lib; \
    printf '%s\n' \
        'd7be5aea272a01d069eaa29b702c28039ea47950aaf74d0e2130f28d8160c7c8  libgmp.so.10.3.2' \
        '67b9c1dffac88953aa70b6d2da330efe646604299d57deea1fb631f27fc078a0  libmpfr.so.4.1.5' \
        '623bce8c068a9d43458609de348a5b06f3b4d7ee8387eb30cf590a8ccea7616e  libmpc.so.3.0.0' \
        'c4cf5cfeb50dc28c51a67eb20c5af8f4a889a35795c00bc636b1a032ae2668d4  libz.so.1.2.11' \
        | sha256sum -c -; \
    cp -a libgmp.so* libmpfr.so* libmpc.so* libz.so* /opt/pb740-host-libs/
# The scripts require exactly this LDC release (Druntime/Phobos sources match).
ARG LDC_VERSION=1.43.0
ARG LDC_SHA256=35805db60f47fd1a162b2035da84d96beec37e6d1e7b1edf60498a90acfaedce
ARG LDC_SRC_SHA256=d655aad0daf0ce9a17b2ffffb947bb79ec6968bc7fb88bc918316dbe78c616e7
RUN set -eux; \
    url=https://github.com/ldc-developers/ldc/releases/download/v${LDC_VERSION}; \
    curl -fsSL --retry 3 -o /tmp/ldc.tar.xz "$url/ldc2-${LDC_VERSION}-linux-x86_64.tar.xz"; \
    echo "${LDC_SHA256}  /tmp/ldc.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/ldc /opt/ldc-src; \
    tar -xJf /tmp/ldc.tar.xz -C /opt/ldc --strip-components=1 --no-same-owner; \
    rm /tmp/ldc.tar.xz; \
    curl -fsSL --retry 3 -o /opt/ldc-src/ldc-${LDC_VERSION}-src.tar.gz \
        "$url/ldc-${LDC_VERSION}-src.tar.gz"; \
    echo "${LDC_SRC_SHA256}  /opt/ldc-src/ldc-${LDC_VERSION}-src.tar.gz" | sha256sum -c -
COPY --chmod=755 tools/deps.sh /usr/local/bin/dreader-deps
RUN dreader-deps fetch /opt/deps-src

# Compilers and runtime tools. The stages after this one run without network.
FROM ${DEBIAN_IMAGE} AS toolchain
# g++ only lets CMake configure the LDC runtime project, which enables C++
# for its integration tests; the built Druntime/Phobos targets use none.
RUN set -eux; \
    apt-get update; \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bash binutils cmake g++ ninja-build patch python3 qemu-user; \
    rm -rf /var/lib/apt/lists/*
COPY --from=fetch /opt/pb740-sdk /opt/pb740-sdk
COPY --from=fetch /opt/pb740-host-libs /opt/pb740-host-libs
COPY --from=fetch /opt/ldc /opt/ldc
COPY --from=fetch /opt/ldc-src /opt/ldc-src
COPY --chmod=755 docker/pb740-sdk-cc docker/pb740-sdk-cxx /usr/local/bin/
# PB740_IN_SDK_CONTAINER makes the project scripts call the SDK compiler,
# its linker and QEMU directly instead of starting a container.
ENV PATH=/opt/ldc/bin:$PATH \
    PBMD_SDK=/opt/pb740-sdk \
    LD_LIBRARY_PATH=/opt/pb740-host-libs \
    PB740_CACHE_ROOT=/opt/pb740-cache \
    PB740_STRIP=/opt/pb740-sdk/usr/bin/arm-obreey-linux-gnueabi-strip \
    PB740_IN_SDK_CONTAINER=1
RUN set -eux; \
    ldc2 --version | grep -F 'LDC - the LLVM D compiler (1.43.0)'; \
    pb740-sdk-cc --version; \
    pb740-sdk-cxx --version; \
    qemu-arm --version

# The ARM static libraries.
FROM toolchain AS deps
COPY --from=fetch /opt/deps-src /tmp/deps-src
COPY --chmod=755 tools/deps.sh /usr/local/bin/dreader-deps
ARG JOBS=4
RUN --network=none set -eux; \
    PB740_DEPS_JOBS=${JOBS} dreader-deps build arm /tmp/deps-src /opt/pb740-cache/deps/arm; \
    rm -rf /tmp/deps-src

# The SDK image: tools/develop.sh and the ARM build and test scripts use it
# with the repository mounted at /app. The link scripts expect /deps.
FROM toolchain AS sdk
COPY --from=deps /opt/pb740-cache/deps /opt/pb740-cache/deps
RUN --network=none ln -s /opt/pb740-cache/deps /deps
WORKDIR /app
CMD ["bash"]

# The ARM runtime, reader, media worker and the package.
FROM sdk AS build
ARG JOBS=4
ENV PB740_RUNTIME_JOBS=${JOBS}
COPY . /app
RUN --network=none set -eux; \
    tools/ui/build.sh arm; \
    tools/ui/package.sh out/dreader

FROM scratch AS package
COPY --from=build /app/out/ /
