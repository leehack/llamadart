#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

target=''
project=''
configuration=''
zone=''
image=''
evidence=''
dry_run=false
iap_tag=llamadart-validation-iap
while (($#)); do
  case "$1" in
    --dry-run) dry_run=true; shift; continue ;;
    --target|--project|--configuration|--zone|--image-name|--evidence-dir|--iap-tag)
      [[ $# -ge 2 && -n $2 && $2 != --* ]] || fail "Missing value for $1" ;;
    *) fail "Unknown option: $1" ;;
  esac
  case "$1" in
    --target) target=$2 ;;
    --project) project=$2 ;;
    --configuration) configuration=$2 ;;
    --zone) zone=$2 ;;
    --image-name) image=$2 ;;
    --evidence-dir) evidence=$2 ;;
    --iap-tag) iap_tag=$2 ;;
  esac
  shift 2
done

for value in "$project" "$configuration" "$zone" "$image" "$iap_tag"; do
  [[ $value =~ ^[a-z]([a-z0-9-]*[a-z0-9])?$ ]] || fail 'Expected explicit GCE names for project, configuration, zone, image and IAP tag'
done
[[ "${#image}" -le 58 ]] || fail 'Image name must leave room for the bake VM prefix'
[[ -n $evidence ]] || fail 'Required option: --evidence-dir'
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
checkout=$(git -C "$script_dir" rev-parse --show-toplevel)
checkout=$(cd "$checkout" && pwd -P)
evidence=$(python3 -c 'from pathlib import Path; import sys; print(Path(sys.argv[1]).resolve())' "$evidence")
case "$evidence/" in "$checkout/"*) fail 'Evidence directory must be outside the checkout' ;; esac

metadata=block-project-ssh-keys=TRUE
startup="startup-script=$script_dir/linux_startup.sh"
disk_size=12
maintenance=TERMINATE
extra=()
case "$target" in
  linux-x64)
    machine=e2-standard-4
    source=(--image=projects/ubuntu-os-accelerator-images/global/images/ubuntu-accelerator-2404-amd64-with-nvidia-580-v20261205)
    maintenance=MIGRATE ;;
  linux-arm64)
    machine=t2a-standard-8
    source=(--image=projects/ubuntu-os-cloud/global/images/ubuntu-2404-noble-arm64-v20261217) ;;
  windows-x64)
    machine=g2-standard-4
    source=(--image-project=windows-cloud --image-family=windows-2022)
    disk_size=60
    startup="windows-startup-script-ps1=$script_dir/windows_startup.ps1"
    metadata="$metadata,enable-windows-ssh=TRUE,sysprep-specialize-script-cmd=googet -noconfirm=true install google-compute-engine-ssh"
    extra=('--accelerator=type=nvidia-l4,count=1') ;;
  *) fail 'Target must be linux-x64, linux-arm64, or windows-x64' ;;
esac

vm="bake-$image"
disk_path="/projects/$project/zones/$zone/disks/$vm"
gc=(gcloud "--configuration=$configuration" "--project=$project" --quiet)
create=(compute instances create "$vm" "--zone=$zone" "--machine-type=$machine" "${source[@]}"
  "--boot-disk-size=${disk_size}GB" --boot-disk-type=pd-balanced --boot-disk-auto-delete
  "--labels=llamadart-validation=$vm" --max-run-duration=35m --instance-termination-action=DELETE
  "--maintenance-policy=$maintenance" --no-service-account --no-scopes
  "--metadata=$metadata" "--metadata-from-file=$startup" --network=default "--tags=$iap_tag"
  --format=json ${extra[@]+"${extra[@]}"})
instances=(compute instances list "--filter=name=$vm" --format=json)
disks=(compute disks list "--filter=name=$vm" --format=json)
boot_disk=(compute disks describe "$vm" "--zone=$zone" --format=json)
serial=(compute instances get-serial-port-output "$vm" "--zone=$zone" --port=1)
describe=(compute instances describe "$vm" "--zone=$zone" --format=json)
stop=(compute instances stop "$vm" "--zone=$zone")
capture=(compute images create "$image" "--source-disk=$vm" "--source-disk-zone=$zone"
  --storage-location=us "--description=llamadart validation $target" --format=json)
delete=(compute instances delete "$vm" "--zone=$zone" --delete-disks=boot)

print_command() {
  printf '%q ' "${gc[@]}" "$@"
  printf '\n'
}

if $dry_run; then
  print_command "${instances[@]}"
  print_command "${disks[@]}"
  print_command "${create[@]}"
  print_command "${boot_disk[@]}"
  print_command "${serial[@]}"
  print_command "${describe[@]}"
  if [[ $target != windows-x64 ]]; then print_command "${stop[@]}"; fi
  print_command "${capture[@]}"
  print_command "${instances[@]}"
  print_command "${delete[@]}"
  print_command "${instances[@]}"
  print_command "${disks[@]}"
  exit
fi

command -v jq >/dev/null || fail 'jq is required'
umask 077
mkdir -p "$evidence"
[[ -z $(ls -A "$evidence") ]] || fail 'Evidence directory must be empty'
"${gc[@]}" "${instances[@]}" > "$evidence/before-instances.json"
"${gc[@]}" "${disks[@]}" > "$evidence/before-disks.json"
for inventory in "$evidence"/before-{instances,disks}.json; do
  jq -e 'type == "array" and length == 0' "$inventory" >/dev/null ||
    fail 'Bake VM or disk name is already in use'
done

instance_id=
owned_vm() {
  jq -e --arg vm "$vm" --arg zone "$zone" --arg id "$instance_id" --arg disk "$disk_path" '
    (if type == "array" then if length == 1 then .[0] else null end else . end) |
    .name == $vm and .labels["llamadart-validation"] == $vm and
    (.zone | endswith("/zones/" + $zone)) and
    ($id == "" or .id == $id) and
    (.disks | length == 1 and (.[0] |
      .boot == true and .autoDelete == true and (.source | endswith($disk))))
  ' "$1" >/dev/null
}

cleanup() {
  local status=$?
  trap - EXIT
  trap '' INT TERM
  "${gc[@]}" "${instances[@]}" > "$evidence/cleanup-instances.json" ||
    fail 'Could not inventory bake VM'
  if ! jq -e 'type == "array" and length == 0' "$evidence/cleanup-instances.json" >/dev/null; then
    owned_vm "$evidence/cleanup-instances.json" ||
      fail 'Cleanup refused: bake VM or disk ownership mismatch'
    "${gc[@]}" "${delete[@]}" || fail 'Bake VM and boot disk deletion failed'
  fi
  "${gc[@]}" "${instances[@]}" > "$evidence/after-instances.json" ||
    fail 'Could not verify VM deletion'
  "${gc[@]}" "${disks[@]}" > "$evidence/after-disks.json" ||
    fail 'Could not verify boot disk deletion'
  for inventory in "$evidence"/after-{instances,disks}.json; do
    jq -e 'type == "array" and length == 0' "$inventory" >/dev/null ||
      fail 'Bake VM or disk remains after cleanup'
  done
  printf 'Verified bake VM and boot disk are absent: %s\n' "$vm"
  exit "$status"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
"${gc[@]}" "${create[@]}" > "$evidence/create.json"
instance_id=$(jq -er '
  if length == 1 and .[0].scheduling.instanceTerminationAction == "DELETE"
    and .[0].scheduling.maxRunDuration != null then .[0].id else empty end
' "$evidence/create.json") || fail 'Provider did not confirm the exact VM and deletion deadline'
"${gc[@]}" "${boot_disk[@]}" > "$evidence/source-disk.json"

ready=false
deadline=$((SECONDS + 30*60))
while ((SECONDS < deadline)); do
  if "${gc[@]}" "${serial[@]}" > "$evidence/serial.log" 2> "$evidence/serial.err"; then
    if grep -q LLAMADART_IMAGE_SETUP_FAILED "$evidence/serial.log"; then
      fail "Guest image setup failed, see $evidence/serial.log"
    fi
    if grep -q LLAMADART_IMAGE_SETUP_COMPLETE "$evidence/serial.log"; then
      "${gc[@]}" "${describe[@]}" > "$evidence/guest.json"
      owned_vm "$evidence/guest.json" || fail 'Bake VM or disk ownership mismatch'
      # Windows must shut down from GCESysprep before its disk is captured.
      if [[ $target != windows-x64 ]]; then
        "${gc[@]}" "${stop[@]}"
        ready=true
        break
      elif jq -e '.status == "TERMINATED"' "$evidence/guest.json" >/dev/null; then
        ready=true
        break
      fi
    fi
  fi
  sleep 10
done
$ready || fail "Guest image setup did not complete, see $evidence/serial.log"
"${gc[@]}" "${capture[@]}" > "$evidence/image.json"
architecture=X86_64
if [[ $target == linux-arm64 ]]; then architecture=ARM64; fi
jq -e --arg arch "$architecture" '.id != null and .status == "READY" and .architecture == $arch' \
  "$evidence/image.json" >/dev/null || fail 'Captured image is not ready or has the wrong architecture'
