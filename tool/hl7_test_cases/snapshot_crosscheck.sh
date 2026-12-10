#!/bin/bash
# Has HL7's validator CLI generate the snapshots run_suite.dart wrote with
# --snapshots=<dir>, in the same test context (FHIR version, packages, the
# test's files), and compares the two, one line per definition, as it goes.
#
#   tool/hl7_test_cases/snapshot_crosscheck.sh <dump dir> <validator dir> <out.tsv>
#
# Needs ~/.fhir/validator_cli.jar (HL7's validator). HL7's CLI is given the
# definition as the test's file has it, without its snapshot.
# JAR=<path>: the validator CLI to run (default ~/.fhir/validator_cli.jar);
# WORK=<dir>: where its inputs, outputs and logs go (default <dump>/java).
# COMPARE_ONLY=1: compare again what an earlier run left in <dump>/java,
# without running HL7's CLI.
set -u
dump=${1:?dump dir}
vdir=${2:?validator dir}
out=${3:?out.tsv}
here=$(cd "$(dirname "$0")" && pwd)
work="${WORK:-$dump/java}"
jar="${JAR:-$HOME/.fhir/validator_cli.jar}"
mkdir -p "$work"
printf 'file\turl\tjava_rc\tresult\n' > "$out"
while IFS=$'\t' read -r file version url packages files _; do
  base="${file%.json}"
  # the definition, from the test's own files, without a snapshot
  python3 -I "$here/snapshot_compare.py" extract "$vdir" "$url" "$files" \
    "$work/$base.in.json" || {
    printf '%s\t%s\t\tnot found in the test files\n' "$file" "$url" >> "$out"
    continue
  }
  igs=()
  IFS=',' read -ra pk <<< "$packages"
  for p in "${pk[@]}"; do [ -n "$p" ] && igs+=(-ig "$p"); done
  IFS=',' read -ra fs <<< "$files"
  for f in "${fs[@]}"; do [ -n "$f" ] && igs+=(-ig "$vdir/$f"); done
  ver=$(python3 -I -c 'import sys;print({"4.0":"4.0.1","4.3":"4.3.0","5.0":"5.0.0"}[sys.argv[1]])' "$version")
  [ "${COMPARE_ONLY:-}" = 1 ] || (cd "$work" && timeout 900 java -jar "$jar" snapshot \
    "$base.in.json" -version "$ver" "${igs[@]}" -tx n/a \
    -output "$base.java.json" > "$base.log" 2>&1)
  rc=$?
  [ "${COMPARE_ONLY:-}" = 1 ] && rc=
  result=$(python3 -I "$here/snapshot_compare.py" compare \
    "$dump/$file" "$work/$base.java.json")
  printf '%s\t%s\t%s\t%s\n' "$file" "$url" "$rc" "$result" >> "$out"
done < "$dump/index.tsv"
echo '# finished' >> "$out"
