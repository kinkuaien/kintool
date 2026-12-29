#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d /tmp/kintool-size-benchmark.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
# Old code is read from this project's public release, never downloaded.
git show v0.9.27:Shared/FileSizeReport.swift |
    sed 's/MeasuredSize/BaselineSize/g; s/FileSizeReport/BaselineReport/g' >"$stage/Baseline.swift"
COPYFILE_DISABLE=1 cp Shared/FileSizeReport.swift Tests/SizeBenchmark/main.swift "$stage/"
xcrun swiftc -j 1 -O -whole-module-optimization "$stage/FileSizeReport.swift" "$stage/Baseline.swift" "$stage/main.swift" -o "$stage/compare"
"$stage/compare" "$stage/files"
