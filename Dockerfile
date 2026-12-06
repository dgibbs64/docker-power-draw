FROM ubuntu:26.04

ARG DEBIAN_FRONTEND=noninteractive

LABEL maintainer="Daniel Gibbs <me@danielgibbs.co.uk>" \
  org.opencontainers.image.title="Power Draw" \
  org.opencontainers.image.description="CPU, memory and GPU load generator for drawing power on purpose" \
  org.opencontainers.image.url="https://github.com/dgibbs64/docker-power-draw" \
  org.opencontainers.image.source="https://github.com/dgibbs64/docker-power-draw" \
  org.opencontainers.image.vendor="dgibbs64" \
  org.opencontainers.image.licenses="MIT"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# hadolint ignore=DL3008
RUN echo "**** Install load generators ****" \
  && apt-get update \
  && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    ffmpeg \
    intel-media-va-driver-non-free \
    libmfx-gen1.2 \
    mesa-va-drivers \
    pciutils \
    stress-ng \
    vainfo \
  && apt-get -y autoremove \
  && apt-get -y clean \
  && rm -rf /usr/share/man /usr/share/doc /usr/share/info /usr/share/lintian /usr/share/locale/* \
  && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

COPY docker-entrypoint.sh /docker-entrypoint.sh
RUN chmod +x /docker-entrypoint.sh

ENTRYPOINT ["/docker-entrypoint.sh"]
