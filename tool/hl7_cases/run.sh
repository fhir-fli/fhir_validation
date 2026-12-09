#!/usr/bin/env bash
# Validates the fixed[x]/pattern[x] cases with HL7's validator_cli and with
# ours, writing hl7-7.0.2.txt and ours.tsv beside this script.
# Usage: tool/hl7_cases/run.sh <work dir> [validator_cli.jar]
# Needs ~/.fhir/packages/hl7.fhir.r4b.core#4.3.0 and Java. About 2 minutes.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/../.." && pwd)"
WORK="$1"
JAR="${2:-$HOME/.fhir/validator_cli.jar}"
python3 -I "$HERE/make_cases.py" "$PKG/test/fixtures/r4b" "$WORK"
(cd "$WORK" && java -jar "$JAR" in/*.json -version 4.3.0 -tx n/a -ig ig \
  > "$HERE/hl7-7.0.2.txt" 2>&1) || true
(cd "$PKG" && dart run tool/validate_examples.dart "$WORK/in" "$HERE/ours.tsv" \
  "$HOME/.fhir/packages/hl7.fhir.r4b.core#4.3.0/package" "$WORK/ig")
