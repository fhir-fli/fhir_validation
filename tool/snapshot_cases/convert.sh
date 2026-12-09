#!/usr/bin/env bash
# Converts the XML files of HL7's snapshot-generation tests
# (FHIR/fhir-test-cases r5/snapshot-generation) to JSON with HL7's own
# validator_cli, since this package reads JSON only. JSON files are copied.
#
#   tool/snapshot_cases/convert.sh <snapshot-generation dir> <out dir>
#
# <out dir>/<name>.json for every <name>.xml and <name>.json in the suite.
set -euo pipefail
src=$1
out=$2
jar=${VALIDATOR_JAR:-$HOME/.fhir/validator_cli.jar}
mkdir -p "$out/xml"
cp "$src"/*.xml "$out/xml/"
rm -f "$out/xml/manifest.xml"
cp "$src"/*.json "$out/"
java -jar "$jar" convert -version=5.0.0 -tx n/a -outputSuffix=json \
  "$out"/xml/*.xml > "$out/convert.log" 2>&1
for f in "$out"/xml/*.xml.json; do
  b=$(basename "$f" .xml.json)
  mv "$f" "$out/$b.json"
done
echo "xml: $(ls "$out"/xml/*.xml | wc -l); json now: $(ls "$out"/*.json | wc -l)"
