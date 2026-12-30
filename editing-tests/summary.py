import json, sys
r = json.load(open(sys.argv[1]))
bad = [c["name"] for c in r["checks"] if not c["pass"]]
print("%s: %d/%d pass%s" % (sys.argv[2], r["passed"], r["total"], "" if not bad else " FAIL: " + "; ".join(bad)))
sys.exit(0 if r["allPass"] else 1)
