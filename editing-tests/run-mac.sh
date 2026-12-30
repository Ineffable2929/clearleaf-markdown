#!/bin/zsh
# Clearleaf Mac editor checks. Uses a test copy with bundle id com.example.clearleaf.editor-test,
# made-up files in a temp folder, and never your real app, its preferences or your documents.
set -u
setopt pipefail
cd "$(dirname "$0")/.."
TID=com.example.clearleaf.editor-test
ROOT=$(mktemp -d /tmp/clearleaf-mac-tests.XXXXXX)
APP=$ROOT/Clearleaf.app
BIN=$APP/Contents/MacOS/Clearleaf
OUT=${1:-$ROOT/evidence}
FIX=$ROOT/fixtures
SUPPORT="$HOME/Library/Application Support/$TID"
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p "$OUT" "$FIX"
# Old reports must not stand in for this run.
rm -f "$OUT"/*-results.json(N) "$OUT"/crash-expected.json "$OUT"/offline/webview-report.json "$OUT"/themes[12]/theme-results.json(N)
fail=0
note() { print -- "$*" | tee -a "$OUT/run.log"; }
reset_test_state() { defaults delete $TID >/dev/null 2>&1; rm -rf "$SUPPORT"; }
# Run the test app and wait, with a 120 s watchdog.
run_app() {
  "$@" &
  local pid=$!
  ( sleep 120; kill -9 $pid ) >/dev/null 2>&1 &
  local dog=$!
  wait $pid; local rc=$?
  kill $dog 2>/dev/null
  return $rc
}
summary() { /usr/bin/python3 editing-tests/summary.py "$1" "$2"; }

note "== build isolated test copy"
DEST=$APP BUNDLE_ID=$TID TEST_COPY=1 zsh build.sh >>"$OUT/run.log" 2>&1 || { note "build FAILED"; exit 1; }
note "test copy id: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' $APP/Contents/Info.plist)"

note "== Foundation editing tests (shared Editing.swift)"
xcrun swiftc -parse-as-library -module-cache-path /tmp/clearleaf-test-module-cache iPad/Sources/Editing.swift editing-tests/main.swift -o $ROOT/editing-tests >>"$OUT/run.log" 2>&1
if $ROOT/editing-tests >"$OUT/foundation.log" 2>&1; then note "foundation: $(grep -c '^PASS' $OUT/foundation.log) pass"; else note "foundation FAILED"; tail -3 "$OUT/foundation.log"; fail=1; fi

NODE=$(command -v node || ls /opt/homebrew/bin/node /usr/local/bin/node 2>/dev/null | head -1)
if [[ -n $NODE ]]; then
  if $NODE tests/parser-test.cjs >"$OUT/parser.log" 2>&1; then note "parser: $(cat $OUT/parser.log)"; else note "parser FAILED"; fail=1; fi
else note "parser: SKIPPED (node not found)"; fi

reset_test_state
note "== editor run (ends in a simulated crash)"
run_app open -g -n -W -a $APP --args --verify-editor $FIX $OUT
summary $OUT/editor-results.json editor | tee -a "$OUT/run.log" || fail=1

note "== relaunch after crash"
run_app open -g -n -W -a $APP --args --verify-recover $FIX $OUT
summary $OUT/recover-results.json recover | tee -a "$OUT/run.log" || fail=1

note "== damaged checkpoint"
print -n '{"text": "half a draf' > "$SUPPORT/Markdown/draft.json"
run_app open -g -n -W -a $APP --args --verify-damaged $OUT
summary $OUT/damaged-results.json damaged | tee -a "$OUT/run.log" || fail=1

note "== open event from Finder-style open"
reset_test_state
cat > $FIX/Open\ me.md <<'MD'
# Opened from Finder 🍃

| Name | Value |
| --- | --- |
| Café | 日本語 |
MD
run_app open -g -n -W -a $APP $FIX/Open\ me.md --args --verify-open $OUT
/usr/bin/python3 - "$OUT/open-results.json" <<'PY' | tee -a "$OUT/run.log" || fail=1
import json,sys
r=json.load(open(sys.argv[1])); d=json.loads(r["dom"])
ok=r["title"]=="Open me.md" and r["subtitle"]=="Saved" and not r["dirty"] and d["h1"]=="Opened from Finder 🍃" and d["tables"]==1 and d["scripts"]==0 and d["requests"]==0 and r["version"]=="1.2"
print("open event:", "PASS" if ok else "FAIL", r["title"], r["subtitle"], d)
sys.exit(0 if ok else 1)
PY

note "== reader safety under network-denied sandbox (existing --verify)"
cat > $FIX/malicious.md <<'MD'
# Safety sample

<script>window.PWNED=true</script>
<img src="https://example.com/pixel.png" onerror="window.PWNED=true">
<iframe src="https://example.com"></iframe>
<style>@import url(https://example.com/x.css)</style>

![remote](https://example.com/remote.png)

[bad](javascript:alert(1)) [data](data:text/html,hi) [file](file:///etc/passwd) [good](https://example.com)

| A | B |
| - | - |
| 日本語 | Café |
MD
before=$(shasum -a 256 $FIX/malicious.md); mt=$(stat -f %m $FIX/malicious.md)
mkdir -p $OUT/offline
run_app sandbox-exec -f tests/offline.sb $BIN --verify $FIX/malicious.md $OUT/offline >>"$OUT/run.log" 2>&1
/usr/bin/python3 - "$OUT/offline/webview-report.json" <<'PY' | tee -a "$OUT/run.log" || fail=1
import json,sys
r=json.load(open(sys.argv[1])); d=json.loads(r["dom"])
ok=d["title"]=="Safety sample" and d["scripts"]==0 and d["images"]==0 and d["frames"]==0 and d["links"]==["https://example.com"] and not d["attack"] and not r["documentJavaScript"] and d["tables"]==1
print("offline malicious:", "PASS" if ok else "FAIL", d["links"], "scripts", d["scripts"], "images", d["images"])
sys.exit(0 if ok else 1)
PY
[[ $(shasum -a 256 $FIX/malicious.md) == $before && $(stat -f %m $FIX/malicious.md) == $mt ]] && note "malicious source unchanged: PASS" || { note "malicious source changed: FAIL"; fail=1; }

note "== themes (existing --verify-themes, twice for persistence)"
reset_test_state
mkdir -p $OUT/themes1 $OUT/themes2
run_app $BIN --verify-themes $FIX/malicious.md $OUT/themes1 >>"$OUT/run.log" 2>&1
run_app $BIN --verify-themes $FIX/malicious.md $OUT/themes2 >>"$OUT/run.log" 2>&1
/usr/bin/python3 - "$OUT/themes1/theme-results.json" "$OUT/themes2/theme-results.json" <<'PY' | tee -a "$OUT/run.log" || fail=1
import json,sys
a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2]))
def good(r): return r.get("completed") and r["sourceBytesUnchanged"] and r["mtimeUnchanged"] and r["documentJavaScriptDisabled"] and all(all(v for v in t.values() if isinstance(v,bool)) for t in r["themes"])
ok=good(a) and good(b) and b["launchTheme"]=="Plum" and abs(b["launchZoom"]-a["persistedZoom"])<1e-6
print("themes:", "PASS" if ok else "FAIL", "run1", good(a), "run2", good(b), "relaunch", b["launchTheme"], b["launchZoom"])
sys.exit(0 if ok else 1)
PY

note "== clean up test state"
reset_test_state
$LSREG -u $APP >/dev/null 2>&1
note "evidence: $OUT"
[[ $fail == 0 ]] && note "ALL MAC CHECKS PASS" || note "SOME CHECKS FAILED"
exit $fail
