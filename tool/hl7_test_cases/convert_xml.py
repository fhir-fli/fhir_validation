#!/usr/bin/env python3
"""Converts the XML files HL7's validator tests load as definitions to JSON.

HL7's runner (ValidationTests.java) reads a test's "supporting", "profiles"
and profile "source" files in the test's FHIR version, and its "supporting5"
files as FHIR 5.0.0. This package reads JSON only, so each such XML file is
converted with HL7's own validator_cli, in the version HL7 reads it in:

    tool/hl7_test_cases/convert_xml.py <validator dir> <out dir>

writes <out dir>/<fhir version>/<file>.json for each, and
<out dir>/convert-<fhir version>.log. run_suite.dart reads them with
--converted=<out dir>. The jar is $VALIDATOR_JAR, else
~/.fhir/validator_cli.jar.
"""

import json
import os
import shutil
import subprocess
import sys

VERSIONS = {"4.0": "4.0.1", "4.3": "4.3.0", "5.0": "5.0.0"}


def wanted(manifest):
    """(fhir version, file) for every XML definition file a test loads."""
    pairs = set()

    def add(test, version):
        for key in ("supporting", "profiles"):
            for f in test.get(key, []):
                if f.endswith(".xml"):
                    pairs.add((version, f))
        for f in test.get("supporting5", []):
            if f.endswith(".xml"):
                pairs.add(("5.0.0", f))
        profile = test.get("profile")
        if isinstance(profile, dict):
            add(profile, version)
            source = profile.get("source", "")
            if source.endswith(".xml"):
                pairs.add((version, source))

    for group in manifest["suites"]:
        for suite in group["suites"]:
            version = VERSIONS.get(suite["version"])
            if version is None:
                continue
            for test in suite["tests"]:
                add(test, version)
    return pairs


def main():
    src, out = sys.argv[1], sys.argv[2]
    jar = os.environ.get(
        "VALIDATOR_JAR", os.path.expanduser("~/.fhir/validator_cli.jar")
    )
    with open(os.path.join(src, "manifest.json")) as f:
        pairs = wanted(json.load(f))
    by_version = {}
    for version, name in pairs:
        by_version.setdefault(version, []).append(name)
    for version, names in sorted(by_version.items()):
        # Rebuilt each time: a file that no longer converts must not leave
        # an earlier run's JSON behind for run_suite to read.
        shutil.rmtree(os.path.join(out, version), ignore_errors=True)
        work = os.path.join(out, version, "xml")
        os.makedirs(work, exist_ok=True)
        copies = []
        for name in sorted(names):
            dest = os.path.join(work, name)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            shutil.copyfile(os.path.join(src, name), dest)
            copies.append(dest)
        log = os.path.join(out, f"convert-{version}.log")
        with open(log, "w") as f:
            rc = subprocess.call(
                ["java", "-jar", jar, "convert", f"-version={version}",
                 "-tx", "n/a", "-outputSuffix=json", *copies],
                stdout=f, stderr=subprocess.STDOUT,
            )
        made = 0
        for name, copy in zip(sorted(names), copies):
            converted = copy + ".json"
            if os.path.exists(converted):
                dest = os.path.join(out, version, name + ".json")
                os.makedirs(os.path.dirname(dest), exist_ok=True)
                os.replace(converted, dest)
                made += 1
            else:
                print(f"{version} {name}: not converted", flush=True)
        print(f"{version}: {made} of {len(names)} converted, exit {rc}",
              flush=True)


if __name__ == "__main__":
    main()
