#!/usr/bin/env bash
# Release gate: build aicordon into a clean directory, scan the sdist and the wheel with guarddog,
# and fail when any rule fires that is not on the exclusion list below.
#
#     scripts/release-scan.sh [OUT_DIR]          # default OUT_DIR: dist
#
# Upload exactly the files this script built and scanned (OUT_DIR/*), never a second build.
#
# Environment:
#     GUARDDOG             guarddog executable to use (default: guarddog on PATH)
#     GUARDDOG_LEGACY      optional guarddog 2.x executable for a second pass with the older rule
#                          set (api-obfuscation, code-execution, exec-base64, ...); CI sets it
#     GUARDDOG_NO_SANDBOX  set to 1 to pass --no-sandbox to guarddog 3 where its kernel sandbox is
#                          unavailable; the output says so
#
# Exit codes: 0 clean, 1 a rule fired, 2 a precondition failed, 3 the scan itself failed.
#
# This script was verified with the guarddog versions pinned below. A different version has
# different rule names and different rules, so it is refused rather than trusted.
set -euo pipefail

GUARDDOG_PIN="3.2.0"
GUARDDOG_LEGACY_PIN="2.10.0"

# The rules this gate exists for, under their names in each pinned version: code execution,
# obfuscation, exfiltration, base64-exec and download-and-run. A run checks they are present, so a
# guarddog that lost them cannot pass the release by saying nothing.
REQUIRED_RULES="threat-runtime-obfuscation-base64exec threat-process-download-exec threat-runtime-dynamic-loader threat-runtime-obfuscation threat-runtime-obfuscation-api threat-network-exfiltration threat-runtime-obfuscation-import-exec"
REQUIRED_RULES_LEGACY="code-execution obfuscation api-obfuscation exfiltrate-sensitive-data exec-base64 download-executable"

# --- exclusions: the ONLY place a guarddog rule is switched off ---------------------------------
# One rule per line: "<rule>  <why>". The reason is public: it is worded the same as the dispute
# text in docs/reports/S0032-vulnetix-dispute.md, and a new entry needs the same reason added there
# (see RELEASE.md). Only `capability-*` rules are listed: they describe what the code CAN do, not a
# malicious pattern. Every `threat-*` rule stays on, so a real dropper, an encoded payload or a
# download-and-run still fails the release even in the files these entries cover. An entry naming a
# rule the running guarddog does not know is skipped for that run (guarddog 2.x has none of these).
EXCLUSIONS=$(cat <<'EOF'
capability-network-download   Intent is an API client: aicordon/intent/detector.py sends the text to POST https://api.inola.ai/v1/infer with urllib, only when the user calls Intent with a key.
capability-network-outbound   The same Intent API request (urllib.request.Request/urlopen); every other hit is pathlib's Path.resolve(), which this rule matches by name.
capability-filesystem-read    A detector reads the documents it is asked to scan (CLI files and stdin), its own data files, the stored Intent key, and the HTTP response of the Intent API.
capability-filesystem-delete  aicordon/intent/credentials.py removes its own temporary file if saving the key fails, and `aicordon logout` deletes the stored key file.
capability-process-spawn      The self-test (python -m aicordon.selftest) runs the aicordon CLI itself as a subprocess with argument lists, no shell, to check exit codes and pipes.
EOF
)

die() { echo "release-scan: $*" >&2; exit 2; }

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
OUT=${1:-dist}
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac

# --- preconditions ------------------------------------------------------------------------------
command -v python3 >/dev/null || die "python3 is not on PATH"
GD=${GUARDDOG:-guarddog}
command -v "$GD" >/dev/null || die "guarddog not found ($GD); install the verified version: pip install guarddog==$GUARDDOG_PIN"

gd_version() { "$1" --version 2>/dev/null | tr -d '[:space:]'; }
have=$(gd_version "$GD")
[ "$have" = "$GUARDDOG_PIN" ] || die "guarddog $have found, this gate is verified with $GUARDDOG_PIN: pip install guarddog==$GUARDDOG_PIN"
if [ -n "${GUARDDOG_LEGACY:-}" ]; then
    command -v "$GUARDDOG_LEGACY" >/dev/null || die "GUARDDOG_LEGACY=$GUARDDOG_LEGACY not found"
    have=$(gd_version "$GUARDDOG_LEGACY")
    [ "$have" = "$GUARDDOG_LEGACY_PIN" ] || die "GUARDDOG_LEGACY is guarddog $have, the legacy pass is verified with $GUARDDOG_LEGACY_PIN"
fi

if python3 -c "import build" 2>/dev/null; then
    BUILD=(python3 -m build --outdir "$OUT" "$ROOT")
elif command -v uv >/dev/null; then
    BUILD=(uv build --out-dir "$OUT" "$ROOT")
else
    die "no build tool: pip install build (or install uv)"
fi

if [ -e "$OUT" ] && [ -n "$(ls -A "$OUT" 2>/dev/null)" ]; then
    die "$OUT is not empty: the gate scans what it builds, into a clean directory (remove it or pass another one)"
fi
mkdir -p "$OUT"
LOG=$(mktemp -d)
trap 'rm -rf "$LOG"' EXIT

# --- build --------------------------------------------------------------------------------------
echo "release-scan: guarddog $GUARDDOG_PIN (pinned)${GUARDDOG_LEGACY:+, legacy pass guarddog $GUARDDOG_LEGACY_PIN}"
echo "release-scan: building into $OUT"
if ! "${BUILD[@]}" >"$LOG/build.log" 2>&1; then
    tail -20 "$LOG/build.log" >&2
    echo "release-scan: FAIL — the build failed" >&2
    exit 3
fi
shopt -s nullglob
sdists=("$OUT"/*.tar.gz)
wheels=("$OUT"/*.whl)
[ ${#sdists[@]} -eq 1 ] && [ ${#wheels[@]} -eq 1 ] || die "expected one sdist and one wheel in $OUT, found: $(ls "$OUT")"
ARTIFACTS=("${sdists[0]}" "${wheels[0]}")

# --- what must and must not be inside -----------------------------------------------------------
# The data files have to ship (a wheel without them fails at import), and the constructs this
# release removed must not come back in any Python source of either artifact.
content=0
python3 - "${ARTIFACTS[@]}" <<'PY' || content=1
import re, sys, tarfile, zipfile
bad = re.compile(rb"\b(marshal|pickle)\b|__import__")
failed = False
for art in sys.argv[1:]:
    if art.endswith(".whl"):
        z = zipfile.ZipFile(art)
        files = {n: (lambda n=n: z.read(n)) for n in z.namelist()}
    else:
        t = tarfile.open(art)
        files = {m.name: (lambda m=m: t.extractfile(m).read()) for m in t.getmembers() if m.isfile()}
    names = list(files)
    need = {"aicordon/picket/data/entities.json": any(n.endswith("aicordon/picket/data/entities.json") for n in names),
            "aicordon/picket/data/engine_*.acb": any(re.search(r"aicordon/picket/data/engine_v\d+_\d{8}_b\d+\.acb$", n) for n in names)}
    for what, ok in need.items():
        if not ok:
            print(f"  MISSING  {art.rsplit('/', 1)[-1]}: {what}")
            failed = True
    for n in names:
        if n.endswith(".py") and "/aicordon/" in "/" + n:
            for i, line in enumerate(files[n]().splitlines(), 1):
                if bad.search(line):
                    print(f"  FORBIDDEN  {art.rsplit('/', 1)[-1]}:{n}:{i}: {line.strip().decode(errors='replace')[:100]}")
                    failed = True
if failed:
    print("  the artifacts are missing data files or hold removed constructs")
sys.exit(1 if failed else 0)
PY

# --- scan ---------------------------------------------------------------------------------------
# $1 guarddog executable, $2 label; prints findings, returns 0 clean / 1 findings / 3 scan error.
scan_with() {
    local gd=$1 label=$2 required=$3 known args=() rule reason status=0
    # The rule names this guarddog knows, as "|a|b|c|", from the choices of --exclude-rules.
    known=$("$gd" pypi scan --help 2>/dev/null | tr -d '\n ' \
            | sed -n 's/.*--exclude-rules\[\([^]]*\)\].*/|\1|/p')
    [ -n "$known" ] || { echo "  ERROR  cannot read the rule list of guarddog $label" >&2; return 3; }
    for rule in $required; do
        [[ "$known" == *"|$rule|"* ]] || { echo "  ERROR  guarddog $label has no rule $rule" >&2; return 3; }
    done
    local used=()
    while read -r rule reason; do
        [ -n "$rule" ] || continue
        if [[ "$known" == *"|$rule|"* ]]; then
            args+=(--exclude-rules "$rule")
            used+=("$rule")
        fi
    done <<<"$EXCLUSIONS"
    if [ "$label" = "$GUARDDOG_PIN" ] && [ "${GUARDDOG_NO_SANDBOX:-0}" = "1" ]; then
        echo "release-scan: WARNING — guarddog runs with --no-sandbox (GUARDDOG_NO_SANDBOX=1)"
        args+=(--no-sandbox)
    fi
    echo "release-scan: guarddog $label, excluded rules: ${used[*]:-none}"
    for art in "${ARTIFACTS[@]}"; do
        local name json
        name=$(basename "$art")
        json="$LOG/$label-$name.json"
        # guarddog 2.x calls a `semgrep` binary installed beside it: its own bin directory goes first.
        if ! PATH="$(dirname "$(command -v "$gd")"):$PATH" \
                "$gd" pypi scan "$art" --output-format=json "${args[@]}" >"$json" 2>"$LOG/$label-$name.err"; then
            tail -5 "$LOG/$label-$name.err" >&2
            echo "  ERROR  guarddog $label could not scan $name" >&2
            status=3
            continue
        fi
        python3 - "$json" "$name" "$label" <<'PY' || { rc=$?; [ $rc -gt $status ] && status=$rc; }
import json, sys
path, name, label = sys.argv[1:]
try:
    d = json.load(open(path, encoding="utf-8"))
except ValueError as e:
    print(f"  ERROR  guarddog {label} gave no JSON for {name}: {e}")
    sys.exit(3)
if d.get("errors"):
    for rule, err in d["errors"].items():
        print(f"  ERROR  {name}: rule {rule} did not run: {str(err)[:200]}")
    sys.exit(3)
n = 0
for rule, hits in sorted((d.get("results") or {}).items()):
    if not hits:
        continue
    if isinstance(hits, list):
        for h in hits:
            n += 1
            what = (h.get("match") or h.get("message") or "").replace("\n", " ")[:80]
            print(f"  FIRED  [{label}] {rule}  {h.get('location', name)}  {what}")
    else:
        n += 1
        print(f"  FIRED  [{label}] {rule}  {name}  {str(hits)[:120]}")
print(f"  {name}: {n} finding(s)")
sys.exit(1 if n else 0)
PY
    done
    return $status
}

status=0
scan_with "$GD" "$GUARDDOG_PIN" "$REQUIRED_RULES" || status=$?
if [ -n "${GUARDDOG_LEGACY:-}" ]; then
    rc=0
    scan_with "$GUARDDOG_LEGACY" "$GUARDDOG_LEGACY_PIN" "$REQUIRED_RULES_LEGACY" || rc=$?
    [ $rc -gt $status ] && status=$rc
fi

if [ $content -ne 0 ] && [ $status -eq 0 ]; then status=1; fi
[ $content -ne 0 ] && echo "release-scan: the content check failed (MISSING/FORBIDDEN above)"

case $status in
    0) echo "release-scan: PASS — no guarddog rule fired on $(basename "${ARTIFACTS[0]}") and $(basename "${ARTIFACTS[1]}") (guarddog $GUARDDOG_PIN${GUARDDOG_LEGACY:+ and $GUARDDOG_LEGACY_PIN}); upload exactly these files" ;;
    1) echo "release-scan: FAIL — findings listed above; fix the code or, for a guarddog false positive, add a reasoned exclusion (RELEASE.md)" ;;
    *) echo "release-scan: FAIL — the scan did not complete (see above)" ;;
esac
exit $status
