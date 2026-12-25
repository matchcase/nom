import sys, time
sys.path.insert(0, ".")
try:
    from cache import get, set as cache_set, delete, clear
except ImportError as e:
    print(f"import failed: {e}"); sys.exit(1)

fails = 0
cache_set("a", 1, 300)
if get("a") != 1: fails += 1; print("FAIL: basic get")
if get("missing", "dflt") != "dflt": fails += 1; print("FAIL: default")
delete("a")
if get("a") is not None: fails += 1; print("FAIL: deleted key still readable")
clear()
cache_set("b", {"x": [1]})
if get("b") != {"x": [1]}: fails += 1; print("FAIL: structured value")

print(f"CACHE CHECK: {'PASS' if fails == 0 else f'FAIL ({fails})'}")
sys.exit(0 if fails == 0 else 1)
