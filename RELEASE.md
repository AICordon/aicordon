# Releasing aicordon

This is the release procedure as far as this repository knows it. The PyPI credentials and the
upload itself live with the maintainer.

## What a release must pass

1. **Self-test.** All checks pass:

   ```bash
   PYTHONPATH=src python3 -m aicordon.selftest            # "passed N, failed 0"
   for m in ac ent norm l2; do PYTHONPATH=src python3 -m aicordon.picket.rule.$m; done
   ```

2. **Build and scan, BEFORE upload.** `scripts/release-scan.sh` builds the sdist and the wheel into an
   empty directory and scans both with [guarddog](https://github.com/DataDog/guarddog). It fails
   (exit code 1) when any guarddog rule fires that is not on the exclusion list, and also when a
   data file is missing from an artifact or a removed construct (`marshal`, `pickle`, `__import__`)
   is back in its Python sources. Exit code 2 is a precondition (wrong guarddog version, no build
   tool, output directory not empty), 3 a scan that did not complete.

   ```bash
   python3 -m venv /tmp/gd3 && /tmp/gd3/bin/pip install "guarddog==3.2.0" build
   python3 -m venv /tmp/gd2 && /tmp/gd2/bin/pip install "guarddog==2.10.0"     # optional second pass
   PATH=/tmp/gd3/bin:$PATH GUARDDOG_LEGACY=/tmp/gd2/bin/guarddog scripts/release-scan.sh dist
   ```

   The script is pinned to the guarddog versions it was verified with (3.2.0, and 2.10.0 for the
   older rule set that reported 1.4.0) and refuses any other: rule names change between versions.
   To move to a newer guarddog, run it on the release candidate, review every new finding, then
   update the pin in the script and in `.github/workflows/release-scan.yml` together.

   The same gate runs in CI (`.github/workflows/release-scan.yml`) on every pull request and every
   `v*` tag; for a tag it keeps the scanned files as a build artifact.

3. **Upload exactly the files the gate scanned** — `dist/*` from step 2, or the artifact of the tag's
   CI run. Never rebuild between the scan and the upload.

   ```bash
   python3 -m twine upload dist/*
   ```

4. **Tag** the release commit `vX.Y.Z` and push the tag.

5. **Scan the published release, AFTER upload.** guarddog then also runs its metadata rules
   (typosquatting, maintainer e-mail domain, repository integrity), which a local file cannot:

   ```bash
   /tmp/gd3/bin/guarddog pypi scan aicordon --version X.Y.Z --output-format=json
   ```

   Pass the same `--exclude-rules` as the script prints. Anything new is a finding to explain in
   the changelog or fix in a follow-up release.

## The exclusion list

The ONLY place a guarddog rule is switched off is the `EXCLUSIONS` block at the top of
`scripts/release-scan.sh`. Every entry is one rule and one line of reason.

The rule for adding an entry:

* there is a reason, written in that line, that a stranger can check against the code;
* the same reason, in the same words, is in the public dispute text
  (`docs/reports/S0032-vulnetix-dispute.md`, or its successor) — an exclusion we would not defend in
  public is not an exclusion, it is a finding;
* only rules that describe a capability (`capability-*`) are candidates. A `threat-*` rule that
  fires is fixed in the code, as 1.4.2 did for the entity patterns; it is never excluded.

The list as of 1.4.2: `capability-network-download`, `capability-network-outbound`,
`capability-filesystem-read`, `capability-filesystem-delete`, `capability-process-spawn` — the Intent
API client, reading the documents a detector is given, the credentials file, and the self-test that
runs the CLI. Every `threat-*` rule stays on.

## Version numbers

The version lives in `pyproject.toml`; `src/aicordon/core/__init__.py` holds the fallback for an
uninstalled source tree. Change both, and add the `CHANGELOG.md` entry, in the release commit.
