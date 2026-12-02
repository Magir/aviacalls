#!/bin/bash
# Качает библиотеки sherpa-onnx для локальной GigaAM в Vendor/sherpa-onnx/lib. Бинарники в git не кладём.
# Версия и сумма зафиксированы: новую версию ставим руками, поменяв обе строки.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=2.0.3
NAME="sherpa-onnx-v$VERSION-osx-arm64-shared-no-tts-lib"
SHA256=fb8854a17d2abd0704217da577a555a6b4b949f509f54f6e5386ded7c74b8818
LIB=Vendor/sherpa-onnx/lib
STAMP=Vendor/sherpa-onnx/.stamp   # какая версия лежит: после смены VERSION старые dylib не подойдут к новому c-api.h

if [ "$(cat "$STAMP" 2>/dev/null)" = "$VERSION $SHA256" ] && [ -f "$LIB/libsherpa-onnx-c-api.dylib" ] && [ -f "$LIB/libonnxruntime.dylib" ]; then exit 0; fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
curl -fsSL --retry 3 -o "$TMP/$NAME.tar.bz2" "https://github.com/k2-fsa/sherpa-onnx/releases/download/v$VERSION/$NAME.tar.bz2"
echo "$SHA256  $TMP/$NAME.tar.bz2" | shasum -a 256 -c --quiet - || { echo "sherpa-onnx: контрольная сумма архива не сошлась" >&2; exit 1; }
tar -xjf "$TMP/$NAME.tar.bz2" -C "$TMP"
mkdir -p "$LIB"
cp "$TMP/$NAME/lib/libsherpa-onnx-c-api.dylib" "$TMP/$NAME/lib/libonnxruntime.dylib" "$LIB/"
echo "$VERSION $SHA256" > "$STAMP"
echo "sherpa-onnx $VERSION → $LIB"
