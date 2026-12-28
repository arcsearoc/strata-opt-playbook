#!/usr/bin/env bash
# Build release artifacts: dist/vX.Y.Z/strata-opt-playbook-X.Y.Z.{zip,skill}
# One zip holds every language. .skill is byte-identical (renamed).
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION | tr -d '[:space:]')
OUT="dist/v${VERSION}"
mkdir -p "$OUT"
rm -f "$OUT"/strata-opt-playbook-*
( cd skills && zip -r -X "../$OUT/strata-opt-playbook-$VERSION.zip" optimization-playbook \
    -x "*.DS_Store" -x "*/.DS_Store" ) > /dev/null
cp "$OUT/strata-opt-playbook-$VERSION.zip" "$OUT/strata-opt-playbook-$VERSION.skill"
shasum -a 256 "$OUT"/strata-opt-playbook-$VERSION.*
echo "built: $OUT/"
