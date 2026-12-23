#!/usr/bin/env bash
set -euo pipefail

url=$1
model=$2
sha256=${3:-}
mkdir -p "$(dirname "$model")"
partial=$(mktemp "${model}.XXXXXX")
trap 'rm -f "$partial"' EXIT

curl_args=(--fail --location --silent --show-error --retry-all-errors
  --connect-timeout 15 --speed-limit 16384 --speed-time 15
  --max-time 120 --retry-max-time 540)
if [[ -n "${HF_TOKEN:-}" ]]; then
  curl_args+=(--header "Authorization: Bearer $HF_TOKEN")
fi

curl "${curl_args[@]}" --retry 10 --output "$partial" "$url"
if [[ -n "$sha256" ]]; then
  digest=$(sha256sum < "$partial")
  if [[ "${digest%% *}" != "$sha256" ]]; then
    printf 'SHA-256 mismatch for %s; downloading again.\n' "${model##*/}" >&2
    : > "$partial"
    curl "${curl_args[@]}" --retry 0 --output "$partial" "$url"
    digest=$(sha256sum < "$partial")
    if [[ "${digest%% *}" != "$sha256" ]]; then
      printf 'SHA-256 mismatch for %s after a fresh download; expected %s.\n' "${model##*/}" "$sha256" >&2
      exit 1
    fi
  fi
fi

mv -f "$partial" "$model"
