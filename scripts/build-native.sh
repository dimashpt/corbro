#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$(uname -s)" != "Darwin" ]; then
  exit 0
fi

NODE_INCLUDE=$(node -e "const p=require('path'); console.log(p.resolve(process.execPath, '../../include/node'))")
if [ ! -f "$NODE_INCLUDE/node_api.h" ]; then
  echo "node_api.h not found at $NODE_INCLUDE" >&2
  exit 1
fi

mkdir -p native
clang++ -std=c++17 -O2 -fobjc-arc \
  -DNODE_GYP_MODULE_NAME=macos_notify \
  -I"$NODE_INCLUDE" \
  -bundle -undefined dynamic_lookup \
  -mmacosx-version-min=12.0 \
  -framework Foundation \
  -framework UserNotifications \
  -framework AppKit \
  native/macos_notify.mm \
  -o native/macos_notify.node

echo "Built native/macos_notify.node"
