#!/bin/bash
# For each profile our published check refused, asks HL7's validator CLI
# (snapshot command) to generate it, one line per profile, as it goes.
#   SCRATCH=<dir> RUN=<published.dart out.tsv> tool/snapshot_cases/hl7_crosscheck.sh
# Needs ~/.fhir/validator_cli.jar.
S=${SCRATCH:?set SCRATCH to a working folder}
mkdir -p $S/jv/err
OUT=$S/jv/err/results.tsv
: > $OUT
awk -F'\t' '$3=="error"{print $1"\t"$2}' ${RUN:?set RUN to a published.dart output tsv} | sort -u | while IFS=$'\t' read pkg url; do
  n=$(echo "$url" | sed 's,.*/,,')
  f=$(python3 -c "
import json,glob,sys
for f in glob.glob(sys.argv[1]+'/*.json'):
    try: j=json.load(open(f,encoding='utf-8-sig'))
    except Exception: continue
    if isinstance(j,dict) and j.get('resourceType')=='StructureDefinition' and j.get('url')==sys.argv[2]: print(f); break
" ~/.fhir/packages/$pkg/package "$url")
  python3 -c "
import json,sys
j=json.load(open(sys.argv[1])); j.pop('snapshot',None); j.pop('text',None)
json.dump(j,open(sys.argv[2],'w'))" "$f" "$S/jv/err/$n.json"
  v=$(python3 -c "
import json,sys;j=json.load(open(sys.argv[1]));print(j.get('fhirVersion','4.0.1'))" "$f")
  (cd $S/jv/err && timeout 600 java -jar ~/.fhir/validator_cli.jar snapshot "$n.json" -version "$v" -ig "$pkg" -tx n/a -output "$n.out.json" > "$n.log" 2>&1)
  rc=$?
  msg=$(grep -i "exception\|error\|unable\|completed successfully" "$S/jv/err/$n.log" | grep -v "^  Load" | head -2 | tr '\t\n' '  ' | cut -c1-300)
  printf '%s\t%s\t%s\t%s\n' "$pkg" "$url" "$rc" "$msg" >> $OUT
done
echo finished >> $OUT
