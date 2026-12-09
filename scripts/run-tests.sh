#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/.build/swiftc-test"
mkdir -p "$BUILD_DIR"

swiftc -swift-version 6 \
  -parse-as-library \
  -emit-module \
  -emit-library \
  -module-name ChromeAutoApproveCore \
  -o "${BUILD_DIR}/libChromeAutoApproveCore.dylib" \
  "${ROOT_DIR}"/Sources/ChromeAutoApproveCore/*.swift

swiftc -swift-version 6 \
  -parse-as-library \
  -I "${BUILD_DIR}" \
  -L "${BUILD_DIR}" \
  -lChromeAutoApproveCore \
  -Xlinker -rpath -Xlinker "${BUILD_DIR}" \
  -o "${BUILD_DIR}/ChromeAutoApproveCoreTests" \
  "${ROOT_DIR}"/Tests/ChromeAutoApproveCoreTests/*.swift

"${BUILD_DIR}/ChromeAutoApproveCoreTests"
