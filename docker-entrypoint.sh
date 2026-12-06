#!/usr/bin/env bash

set -e

CPU_LOAD="${CPU_LOAD:-true}"
CPU_WORKERS="${CPU_WORKERS:-0}"
CPU_METHOD="${CPU_METHOD:-matrixprod}"
MEM_LOAD="${MEM_LOAD:-true}"
MEM_PERCENT="${MEM_PERCENT:-25}"
GPU_LOAD="${GPU_LOAD:-true}"

CPU_SUMMARY="Disabled (CPU_LOAD=false)"
MEM_SUMMARY="Disabled (MEM_LOAD=false)"
GPU_SUMMARY="Disabled (no GPU encoder available)"
BGPIDS=()

cleanup() {
  echo "Shutdown signal received. Stopping load generators..."
  trap - INT TERM
  for pid in "${BGPIDS[@]}"; do
    kill "$pid" 2> /dev/null || true
  done
  wait || true
  exit 0
}

trap cleanup INT TERM

is_enabled() {
  case "${1,,}" in
    1 | true | yes | on) return 0 ;;
    *) return 1 ;;
  esac
}

# --- CPU load ---
if is_enabled "$CPU_LOAD"; then
  echo "Starting CPU load (workers=$CPU_WORKERS, method=$CPU_METHOD, nice=19)..."
  nice -n 19 stress-ng --cpu "$CPU_WORKERS" --cpu-method "$CPU_METHOD" --timeout 24h &
  BGPIDS+=($!)
  CPU_SUMMARY="stress-ng --cpu $CPU_WORKERS --cpu-method $CPU_METHOD (nice=19)"
fi

# --- Memory load ---
if is_enabled "$MEM_LOAD"; then
  echo "Starting memory load (${MEM_PERCENT}% RAM, nice=19)..."
  nice -n 19 stress-ng --vm 1 --vm-bytes "${MEM_PERCENT}%" --vm-method all --timeout 24h &
  BGPIDS+=($!)
  MEM_SUMMARY="stress-ng --vm 1 --vm-bytes ${MEM_PERCENT}% (nice=19)"
fi

# --- GPU source ---
VIDEO_FILE="/data/test.mp4"
if [ -n "$VIDEO_URL" ]; then
  mkdir -p /data
  if [ -f "$VIDEO_FILE" ]; then
    echo "Using existing video file: $VIDEO_FILE"
  else
    echo "Downloading video from: $VIDEO_URL"
    if ! curl -fsSL -o "$VIDEO_FILE" "$VIDEO_URL"; then
      echo "Download failed - falling back to synthetic source"
      VIDEO_URL=""
    fi
  fi
fi

if [ -n "$VIDEO_URL" ] && [ -f "$VIDEO_FILE" ]; then
  GPU_INPUT="-stream_loop -1 -i $VIDEO_FILE"
  GPU_INPUT_DESC="$VIDEO_FILE (looping)"
else
  GPU_INPUT="-f lavfi -i testsrc2=size=1920x1080:rate=60"
  GPU_INPUT_DESC="synthetic 1080p60 (lavfi)"
fi

# --- GPU detection ---
detect_gpu_vendor() {
  local node="$1" vendor_id info
  if [ -n "$node" ] && [ -r "/sys/class/drm/$(basename "$node")/device/vendor" ]; then
    vendor_id=$(cat "/sys/class/drm/$(basename "$node")/device/vendor")
    case "$vendor_id" in
      0x8086) echo "intel" && return ;;
      0x1002) echo "amd" && return ;;
      0x10de) echo "nvidia" && return ;;
    esac
  fi
  info=$(lspci 2> /dev/null | grep -E "VGA|Display|3D" | head -n 1 || true)
  case "$info" in
    *Intel*) echo "intel" ;;
    *NVIDIA*) echo "nvidia" ;;
    *"Advanced Micro Devices"* | *AMD* | *Radeon*) echo "amd" ;;
    *) echo "unknown" ;;
  esac
}

HAS_DRI=0
HAS_VAAPI_ENCODER=0
HAS_VAAPI_RUNTIME=0
HAS_QSV_ENCODER=0
HAS_NVENC_ENCODER=0
HAS_NVENC_RUNTIME=0
NVIDIA_DETECTED=0
VAAPI_DEVICE=""

if [ -e /dev/dri/renderD128 ]; then
  VAAPI_DEVICE="/dev/dri/renderD128"
elif [ -e /dev/dri/card0 ]; then
  VAAPI_DEVICE="/dev/dri/card0"
fi
[ -n "$VAAPI_DEVICE" ] && HAS_DRI=1

if is_enabled "$GPU_LOAD"; then
  echo "Detecting GPU..."
  GPU_VENDOR=$(detect_gpu_vendor "$VAAPI_DEVICE")
  echo "GPU vendor: $GPU_VENDOR (device: ${VAAPI_DEVICE:-none})"

  ENCODERS=$(ffmpeg -hide_banner -encoders 2> /dev/null || true)
  if grep -q "h264_vaapi" <<< "$ENCODERS"; then HAS_VAAPI_ENCODER=1; fi
  if grep -q "h264_qsv" <<< "$ENCODERS"; then HAS_QSV_ENCODER=1; fi
  if grep -q "h264_nvenc" <<< "$ENCODERS"; then HAS_NVENC_ENCODER=1; fi

  if [ "$HAS_VAAPI_ENCODER" -eq 1 ] && [ -n "$VAAPI_DEVICE" ]; then
    if ffmpeg -hide_banner -loglevel error \
      -vaapi_device "$VAAPI_DEVICE" \
      -f lavfi -i testsrc=size=128x72:rate=1 \
      -vf 'format=nv12,hwupload' \
      -frames:v 1 -an -c:v h264_vaapi -f null - > /dev/null 2>&1; then
      HAS_VAAPI_RUNTIME=1
    fi
  fi

  if [ "$GPU_VENDOR" = "nvidia" ] || [ -e /dev/nvidia0 ] || [ -e /dev/nvidiactl ]; then
    NVIDIA_DETECTED=1
  elif command -v nvidia-smi &> /dev/null && nvidia-smi &> /dev/null; then
    NVIDIA_DETECTED=1
  fi

  if [ "$NVIDIA_DETECTED" -eq 1 ] && [ "$HAS_NVENC_ENCODER" -eq 1 ]; then
    if ffmpeg -hide_banner -loglevel error \
      -f lavfi -i testsrc=size=128x72:rate=1 \
      -frames:v 1 -an -c:v h264_nvenc -f null - > /dev/null 2>&1; then
      HAS_NVENC_RUNTIME=1
    fi
  fi

  # --- GPU encode selection ---
  if [ "$GPU_VENDOR" = "intel" ] && [ "$HAS_QSV_ENCODER" -eq 1 ]; then
    export LIBVA_DRIVER_NAME=iHD
    if ffmpeg -hide_banner -loglevel error \
      -f lavfi -i testsrc=size=128x72:rate=1 \
      -frames:v 1 -an -c:v h264_qsv -f null - > /dev/null 2>&1; then
      echo "Intel GPU - using Quick Sync (QSV)"
      # shellcheck disable=SC2086
      ffmpeg $GPU_INPUT -c:v h264_qsv -preset veryslow -b:v 40M -f null - &
      BGPIDS+=($!)
      GPU_SUMMARY="FFmpeg QSV: $GPU_INPUT_DESC (h264_qsv veryslow, 40M)"
    elif [ "$HAS_VAAPI_RUNTIME" -eq 1 ]; then
      echo "Intel QSV unavailable at runtime - falling back to VAAPI"
      # shellcheck disable=SC2086
      ffmpeg -vaapi_device "$VAAPI_DEVICE" $GPU_INPUT \
        -vf 'format=nv12,hwupload' -c:v h264_vaapi -b:v 40M -f null - &
      BGPIDS+=($!)
      GPU_SUMMARY="FFmpeg VAAPI: $GPU_INPUT_DESC (Intel fallback, 40M)"
    else
      echo "Intel GPU: QSV and VAAPI both unavailable at runtime"
      GPU_SUMMARY="Disabled (Intel QSV/VAAPI unavailable at runtime)"
    fi

  elif [ "$NVIDIA_DETECTED" -eq 1 ] && [ "$HAS_NVENC_RUNTIME" -eq 1 ]; then
    echo "NVIDIA GPU - using NVENC (preset p7 for maximum utilisation)"
    # shellcheck disable=SC2086
    ffmpeg $GPU_INPUT -c:v h264_nvenc -preset p7 -b:v 40M -f null - &
    BGPIDS+=($!)
    GPU_SUMMARY="FFmpeg NVENC: $GPU_INPUT_DESC (h264_nvenc p7, 40M)"

  elif [ "$HAS_VAAPI_RUNTIME" -eq 1 ]; then
    echo "GPU vendor $GPU_VENDOR - using VAAPI"
    # shellcheck disable=SC2086
    ffmpeg -vaapi_device "$VAAPI_DEVICE" $GPU_INPUT \
      -vf 'format=nv12,hwupload' -c:v h264_vaapi -b:v 40M -f null - &
    BGPIDS+=($!)
    GPU_SUMMARY="FFmpeg VAAPI: $GPU_INPUT_DESC ($GPU_VENDOR h264_vaapi, 40M)"

  elif [ -e /dev/dxg ] && [ "$HAS_DRI" -ne 1 ]; then
    echo "WSL /dev/dxg detected but /dev/dri not available - GPU idle"
    GPU_SUMMARY="Disabled (WSL: /dev/dri not present)"

  elif [ "$NVIDIA_DETECTED" -eq 1 ]; then
    echo "NVIDIA device found but NVENC failed - is nvidia-container-toolkit installed on the host?"
    GPU_SUMMARY="Disabled (NVIDIA found but NVENC unavailable - check nvidia-container-toolkit)"

  else
    echo "No supported GPU detected - skipping GPU load"
    GPU_SUMMARY="Disabled (no GPU device found)"
  fi
else
  GPU_SUMMARY="Disabled (GPU_LOAD=false)"
fi

if [ "${#BGPIDS[@]}" -eq 0 ]; then
  echo "No load generators enabled. Idling."
  sleep infinity &
  BGPIDS+=($!)
fi

echo ""
echo "All load generators running."
echo "Load summary:"
echo "- CPU:     $CPU_SUMMARY"
echo "- Memory:  $MEM_SUMMARY"
echo "- GPU:     $GPU_SUMMARY"
wait
