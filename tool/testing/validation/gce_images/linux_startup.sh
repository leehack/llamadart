#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "LLAMADART_IMAGE_SETUP_FAILED line=$LINENO"' ERR
export DEBIAN_FRONTEND=noninteractive

apt-get -q -o Acquire::Retries=3 update
apt-get -q -y install ca-certificates curl git libgomp1 libatomic1 python3 unzip xz-utils
if [[ $(uname -m) == x86_64 ]]; then
  apt-get -q -y install libglvnd0 libgl1 libegl1 libglx0 libx11-6 libxext6 libnvidia-gl-580-server libvulkan1 vulkan-tools
  keyring=$(mktemp --suffix=.deb)
  curl --fail --silent --show-error --location --retry 3 -o "$keyring" \
    https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb
  dpkg -i "$keyring"
  rm -f "$keyring"
  apt-get -q -o Acquire::Retries=3 update
  apt-get -q -y install cuda-cudart-12-6 libcublas-12-6
  ldconfig
  dpkg-query -W cuda-cudart-12-6 libcublas-12-6 libnvidia-gl-580-server nvidia-utils-580-server
fi
python3 --version
timeout --version | sed -n '1p'
sha256sum --version | sed -n '1p'
dpkg-query -W libgomp1 libatomic1
apt-get clean
sync
echo LLAMADART_IMAGE_SETUP_COMPLETE
