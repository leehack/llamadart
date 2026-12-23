#!/usr/bin/env bash
set -euo pipefail

rpc_source_dir="${1:?Set LLAMADART_LLAMA_CPP_SRC to the pinned llama.cpp checkout}"
rpc_build_dir="${2:?Pass the RPC build directory}"
rpc_source_commit=7b923e60af99239b876f33c192b736623ab573cf

if [[ "$(git -C "$rpc_source_dir" rev-parse HEAD)" != "$rpc_source_commit" ]] ||
   [[ -n "$(git -C "$rpc_source_dir" status --porcelain --untracked-files=no)" ]]; then
  echo "RPC smoke requires a clean llama.cpp checkout at $rpc_source_commit." >&2
  exit 1
fi

cmake -S "$rpc_source_dir" -B "$rpc_build_dir" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=OFF -DGGML_METAL=OFF \
  -DGGML_RPC=ON -DGGML_BACKEND_DL=ON -DGGML_RPC_RDMA=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=ON
cmake --build "$rpc_build_dir" --target ggml-rpc ggml-rpc-server ggml-cpu -j4
