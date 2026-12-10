#!/usr/bin/env bash
# Builds and runs tool/snapshot_cases/run_cases.dart over HL7's snapshot
# suite: tool/snapshot_cases/run.sh <out.tsv> [test id pattern]
# The suite: ~/.fhir/test-cases/fhir-test-cases/r5/snapshot-generation,
# converted to JSON by convert.sh into ~/.fhir/test-cases/work/snapshot-json.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$1
shift
bin="$out.bin"
dart compile exe "$here/run_cases.dart" -o "$bin" > "$out.compile.log" 2>&1
"$bin" "$HOME/.fhir/test-cases/fhir-test-cases/r5/snapshot-generation/manifest.xml" \
  "$HOME/.fhir/test-cases/work/snapshot-json" "$out" "$@"
