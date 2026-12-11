#!/usr/bin/env bash
# Runs the fuzzer (fuzz_validator.dart) for a total time, restarting it
# when the process dies inside a case (out of memory, or a case past the
# per-run timeout); the next run records that case as a died finding.
#   tool/fuzz/fuzz.sh <compiled fuzzer> <core package dir> <seeds dir> \
#       <out dir> <total seconds> <seed>
set -u
bin=$1 core=$2 seeds=$3 out=$4 total=$5 seed=$6
end=$(( $(date +%s) + total ))
while :; do
  left=$(( end - $(date +%s) ))
  (( left > 0 )) || break
  # The run stops starting cases at `left`; a case still running 600 s
  # after that is killed and recorded as died by the next run.
  timeout $(( left + 600 )) "$bin" "$core" "$seeds" "$out" \
    --seconds="$left" --seed="$seed"
  echo "fuzzer exit $?" >&2
done
# A case killed by the last timeout is recorded by one more, empty, run.
if [[ -e $out/current.json ]]; then
  "$bin" "$core" "$seeds" "$out" --seconds=0 --seed="$seed"
fi
