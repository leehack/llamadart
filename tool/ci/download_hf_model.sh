#!/usr/bin/env bash
set -euo pipefail

url=$1
model=$2
sha256=${3:-}
SECONDS=0
mkdir -p "$(dirname "$model")"
partial=$(mktemp "${model}.XXXXXX")
trap 'rm -f "$partial"' EXIT

curl_args=(--disable --fail --location --silent --show-error --retry-all-errors
  --connect-timeout 15 --speed-limit 16384 --speed-time "${HF_DOWNLOAD_SPEED_TIME:-15}")
if [[ -n "${HF_TOKEN:-}" ]]; then
  curl_args+=(--header "Authorization: Bearer $HF_TOKEN")
fi

curl "${curl_args[@]}" --max-time 360 --retry-max-time 540 \
  --retry 12 --retry-delay "${HF_DOWNLOAD_RETRY_DELAY:-30}" --output "$partial" "$url"
if [[ -n "$sha256" ]]; then
  digest=$(sha256sum < "$partial")
  if [[ "${digest%% *}" != "$sha256" ]]; then
    remaining=$((595 - SECONDS))
    if (( remaining <= 0 )); then
      printf 'SHA-256 mismatch for %s; download budget expired.\n' "${model##*/}" >&2
      exit 1
    fi
    printf 'SHA-256 mismatch for %s; downloading again.\n' "${model##*/}" >&2
    : > "$partial"
    curl "${curl_args[@]}" --max-time "$((remaining < 360 ? remaining : 360))" --retry 0 --output "$partial" "$url"
    digest=$(sha256sum < "$partial")
    if [[ "${digest%% *}" != "$sha256" ]]; then
      printf 'SHA-256 mismatch for %s after a fresh download; expected %s.\n' "${model##*/}" "$sha256" >&2
      exit 1
    fi
  fi
fi

mv -f "$partial" "$model"
