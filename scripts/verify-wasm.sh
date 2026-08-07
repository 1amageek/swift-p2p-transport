#!/usr/bin/env bash
set -euo pipefail

toolchain_identifier="org.swift.64202607231a"
expected_swift_commit="ef761e567dc94ee"
normal_sdk="swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-07-23-a_wasm"
embedded_sdk="swift-6.4.x-DEVELOPMENT-SNAPSHOT-2026-07-23-a_wasm-embedded"

swift_bin="$(xcrun --toolchain "$toolchain_identifier" --find swift)"
swift_version="$($swift_bin --version)"
if [[ "$swift_version" != *"Swift $expected_swift_commit"* ]]; then
  echo "Unexpected Swift compiler. Required commit: $expected_swift_commit" >&2
  echo "$swift_version" >&2
  exit 2
fi

sdk_list="$($swift_bin sdk list)"
for required_sdk in "$normal_sdk" "$embedded_sdk"; do
  if ! grep -Fxq "$required_sdk" <<<"$sdk_list"; then
    echo "Missing required Swift SDK: $required_sdk" >&2
    exit 2
  fi
done

env -u P2P_CORE_EMBEDDED -u P2P_TRANSPORT_EMBEDDED \
  "$swift_bin" build \
  --swift-sdk "$normal_sdk" \
  --target P2PTransportPOSIX \
  -c release \
  --scratch-path .build/wasm-posix-verify

env P2P_CORE_EMBEDDED=1 P2P_TRANSPORT_EMBEDDED=1 \
  "$swift_bin" build \
  --swift-sdk "$embedded_sdk" \
  --target P2PTransportPOSIX \
  -c release \
  --scratch-path .build/embedded-wasm-posix-verify
