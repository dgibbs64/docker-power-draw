FROM ubuntu:26.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update \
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
  && apt-get clean && rm -rf /var/lib/apt/lists/*

WORKDIR /loadburner

COPY --chmod=755 start.sh /loadburner/start.sh

CMD ["/loadburner/start.sh"]
