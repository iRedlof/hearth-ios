# Hearth Brain add-on image. Build from the repository root (brain/ links ../HearthCore by path):
#
#     docker buildx build -f ha/hearth_brain/Dockerfile --build-arg BUILD_VERSION=<version> .
#
# CI passes the version from config.yaml; a build without it is labelled `dev`.
#
# Both base images are pinned by digest; bump the tag and the digest together.

# ---- Build: a release binary with the Swift runtime and Foundation linked in statically ------
FROM swift:6.4-noble@sha256:2bc2056cd84d930f86b8a292858f7696b0e469e95d06cd74f4a542666dd32222 AS build
WORKDIR /src
# Package.resolved pins every dependency; the build resolves exactly those revisions.
COPY HearthCore/ HearthCore/
COPY brain/ brain/
RUN swift build -c release --static-swift-stdlib --force-resolved-versions --package-path brain \
    && install -D -m 0755 "$(swift build -c release --package-path brain --show-bin-path)/HearthBrain" /out/HearthBrain \
    && strip --strip-debug /out/HearthBrain \
    && echo "== HearthBrain size: $(du -h /out/HearthBrain | cut -f1)" \
    && echo "== NEEDED (the binary's own dynamic dependencies)" && readelf -d /out/HearthBrain | grep NEEDED \
    && echo "== ldd HearthBrain (build stage)" && ldd /out/HearthBrain

# ---- Runtime: Ubuntu plus only what the binary loads ------------------------------------------
FROM ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

ARG BUILD_VERSION=dev
ARG BUILD_ARCH=amd64

# ca-certificates: the trust roots for ChargePoint TLS (swift-nio-ssl's BoringSSL is linked in
# statically). libcurl4t64: the brain makes no URLSession call (every request goes through
# AsyncHTTPClient), but FoundationNetworking is still linked (URLRequest/HTTPURLResponse, and
# HearthCore's URLSession code) and lists libcurl.so.4 as NEEDED even with --static-swift-stdlib
# (the build stage prints the NEEDED list). SQLite is compiled into the binary.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libcurl4t64 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 10001 hearth \
    && useradd --system --uid 10001 --gid hearth --no-create-home --home-dir /nonexistent \
        --shell /usr/sbin/nologin hearth

COPY --from=build /out/HearthBrain /usr/local/bin/HearthBrain
COPY ha/hearth_brain/rootfs/usr/local/bin/hearth-brain-start /usr/local/bin/hearth-brain-start

# Fails the build if the runtime image lacks a library the binary needs.
RUN echo "== ldd HearthBrain (runtime image)" && ldd /usr/local/bin/HearthBrain \
    && ! ldd /usr/local/bin/HearthBrain | grep -q "not found"

LABEL \
    io.hass.version="${BUILD_VERSION}" \
    io.hass.type="app" \
    io.hass.arch="${BUILD_ARCH}" \
    org.opencontainers.image.title="Hearth Brain" \
    org.opencontainers.image.description="Home Assistant add-on that watches a ChargePoint waitlist (watch-only)" \
    org.opencontainers.image.source="https://github.com/iRedlof/hearth-ios" \
    org.opencontainers.image.version="${BUILD_VERSION}"

# The internal API, reached on the add-on network only (config.yaml maps no host port).
EXPOSE 8099

# The Supervisor restarts an unhealthy add-on. Bash's /dev/tcp, so the image needs no curl.
HEALTHCHECK --interval=60s --timeout=5s --start-period=30s --retries=3 \
    CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/8099 && printf 'GET /v1/health HTTP/1.1\\r\\nHost: localhost\\r\\nConnection: close\\r\\n\\r\\n' >&3 && grep -q '\"ok\":true' <&3"]

# Starts as root only to hand the Supervisor's root-owned /data to the hearth user, then runs
# /usr/local/bin/HearthBrain as hearth (see hearth-brain-start).
ENTRYPOINT ["/usr/local/bin/hearth-brain-start"]
