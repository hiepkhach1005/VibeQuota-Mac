import ast, os, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if len(sys.argv) < 3: sys.argv[1:] = [os.path.join(ROOT, "windows", "usage_stats.py"), os.path.join(ROOT, "mac", "Sources", "usage_stats_prices.swift")]
src = open(sys.argv[1]).read()
vals = {}
for n in ast.parse(src).body:
    if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Name) and n.targets[0].id in ("PRICES", "LONG_PRICES", "LONG_CONTEXT_THRESHOLDS"):
        vals[n.targets[0].id] = ast.literal_eval(n.value)
out = ["// Generated from windows/usage_stats.py (PRICES, LONG_PRICES, LONG_CONTEXT_THRESHOLDS) by scripts/gen_prices.py.",
       "// Do not edit by hand: change the Python table, then run  python3 scripts/gen_prices.py",
       "// USD per 1M tokens: (input, cached/read, cache-write, output), from Token Watch."]
for name in ("PRICES", "LONG_PRICES"):
    out.append("let %s: [String: (Double, Double, Double, Double)] = [" % name)
    for k, v in vals[name].items():
        out.append('    "%s": (%s),' % (k, ", ".join(repr(float(x)) for x in v)))
    out.append("]")
out.append("let LONG_CONTEXT_THRESHOLDS: [String: Int] = [" + ", ".join('"%s": %d' % kv for kv in vals["LONG_CONTEXT_THRESHOLDS"].items()) + "]")
open(sys.argv[2], "w").write("\n".join(out) + "\n")
