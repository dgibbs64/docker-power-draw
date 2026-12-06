# Power Draw Docker Image

<p align="center">
<a href="https://hub.docker.com/r/dgibbs/power-draw"><img src="https://img.shields.io/docker/pulls/dgibbs/power-draw.svg?style=flat-square&amp;logo=docker&amp;logoColor=white" alt="Docker Pulls"></a>
<a href="https://github.com/dgibbs64/docker-power-draw/actions"><img alt="GitHub Workflow Status" src="https://img.shields.io/github/actions/workflow/status/dgibbs64/docker-power-draw/action-docker-publish.yml?style=flat-square"></a>
<a href="https://github.com/dgibbs64/docker-power-draw/blob/main/LICENSE.md"><img src="https://img.shields.io/github/license/dgibbs64/docker-power-draw?style=flat-square" alt="MIT License"></a></p>

## About

A container that uses electricity on purpose. It loads the CPU, memory and GPU of the host it runs on, and stops cleanly when the container is stopped.

The main use is soaking up power while it is free or cheap. Dynamic tariffs such as Octopus Agile sometimes have negative prices, so you are paid to use electricity, and a few idle servers can turn that into a few hundred extra watts. It also works as a quick burn-in or thermal test.

Every load runs at the lowest CPU priority (`nice 19`), so other services on the host still get the CPU when they need it.

The image is built on Ubuntu 26.04 for `amd64`, rebuilt weekly for base image security updates, and published to [Docker Hub](https://hub.docker.com/r/dgibbs/power-draw) and [GitHub Container Registry](https://github.com/dgibbs64/docker-power-draw/pkgs/container/docker-power-draw):

```text
dgibbs/power-draw
ghcr.io/dgibbs64/docker-power-draw
```

## Tags

| Tag(s)         | Contents                         |
| -------------- | -------------------------------- |
| `latest`       | The current `main` branch        |
| `sha-<commit>` | The image built from that commit |

## Usage

CPU and memory load only:

```bash
docker run -d --name power-draw dgibbs/power-draw:latest
```

Add `--device /dev/dri` for an Intel or AMD GPU, or `--gpus all` for an NVIDIA GPU (see [GPU Load](#gpu-load)):

```bash
docker run -d --name power-draw --device /dev/dri dgibbs/power-draw:latest
```

Stop it when you're done:

```bash
docker stop power-draw && docker rm power-draw
```

### Docker Compose

```yaml
services:
  power-draw:
    image: dgibbs/power-draw:latest
    container_name: power-draw
    pull_policy: always
    restart: unless-stopped
    stop_grace_period: 30s
    environment:
      CPU_WORKERS: 0
      MEM_PERCENT: 25
    devices:
      - /dev/dri:/dev/dri
```

Start with `docker compose up -d` and stop with `docker compose down`. A fuller [`docker-compose.yml`](docker-compose.yml), including the NVIDIA option, is in the repository.

## Environment Variables

| Variable      | Default      | Description                                                                 |
| ------------- | ------------ | --------------------------------------------------------------------------- |
| `CPU_LOAD`    | `true`       | Run the CPU load                                                            |
| `CPU_WORKERS` | `0`          | Number of CPU workers; `0` uses every core                                  |
| `CPU_METHOD`  | `matrixprod` | `stress-ng` CPU method; `matrixprod` is one of the most power-hungry        |
| `MEM_LOAD`    | `true`       | Run the memory load                                                         |
| `MEM_PERCENT` | `25`         | Percentage of RAM the memory load uses                                      |
| `GPU_LOAD`    | `true`       | Run the GPU load, when a supported GPU is found                             |
| `VIDEO_URL`   | (empty)      | Download a video to encode instead of the built-in synthetic 1080p60 source |

Booleans accept `true`/`false`, `yes`/`no`, `on`/`off` or `1`/`0`.

To leave headroom on a busy host, give fewer workers than cores, for example `CPU_WORKERS=$(($(nproc) - 2))`.

## What Uses the Power

| Load   | Tool        | Power                                                                           |
| ------ | ----------- | ------------------------------------------------------------------------------- |
| CPU    | `stress-ng` | By far the largest: every core runs flat out                                    |
| GPU    | `ffmpeg`    | Modest: video encoding uses the GPU's media engine, not its 3D or compute cores |
| Memory | `stress-ng` | Small, a few watts                                                              |

Raise `MEM_PERCENT` with care on a host that runs other services. A high value can push them into swap or trigger the OOM killer, for very little extra power.

## GPU Load

The GPU vendor is read from the render device in `/sys/class/drm`, which works inside containers where `lspci` shows nothing. The container then runs a continuous 40 Mbps H.264 encode with the first method that works:

| GPU           | Encoder                 | Needs                                                   |
| ------------- | ----------------------- | ------------------------------------------------------- |
| Intel         | Quick Sync (`h264_qsv`) | `--device /dev/dri`; falls back to VAAPI if QSV fails   |
| NVIDIA        | NVENC (`h264_nvenc`)    | `--gpus all` and `nvidia-container-toolkit` on the host |
| AMD, or other | VAAPI (`h264_vaapi`)    | `--device /dev/dri`                                     |

If no method works, the GPU load is skipped and the CPU and memory loads still run. The startup log says which path was chosen.

For NVIDIA, install the [NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html) on the host, then pass `--gpus all` or uncomment the `deploy` block in [`docker-compose.yml`](docker-compose.yml). Remove the `devices` block on hosts that have no `/dev/dri`, or the container will not start.

With `VIDEO_URL` set, the file is saved to `/data/test.mp4`. Mount a volume at `/data` to keep it between restarts.

## Logs

Once every load has started, the container logs a summary:

```text
All load generators running.
Load summary:
- CPU:     stress-ng --cpu 0 --cpu-method matrixprod (nice=19)
- Memory:  stress-ng --vm 1 --vm-bytes 25% (nice=19)
- GPU:     FFmpeg QSV: synthetic 1080p60 (lavfi) (h264_qsv veryslow, 40M)
```

## Stopping

`docker stop` (SIGTERM) or `Ctrl+C` stops every load and exits with code 0, usually within a second.

The CPU and memory loads also stop by themselves after 24 hours, so a forgotten container doesn't run them forever. The GPU load keeps going until the container stops.

## Building the Image

```bash
docker build -t docker-power-draw .
```

Pull requests that change the `Dockerfile`, the entrypoint or the publish workflow are built and smoke-tested, but not pushed.
