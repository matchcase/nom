import subprocess, sys
result = subprocess.run(["python3", "test_calc.py"], capture_output=True, text=True, timeout=30)
if result.returncode != 0:
    print("FAIL: seeded test suite does not pass")
    print(result.stderr[:500])
    sys.exit(1)
sys.path.insert(0, ".")
from calc import add, multiply
fails = 0
if add(10, -3) != 7: fails += 1; print("FAIL: add(10,-3)")
if multiply(7, 8) != 56: fails += 1; print("FAIL: multiply(7,8)")
print(f"FIXCALC CHECK: {'PASS' if fails == 0 else f'FAIL ({fails})'}")
sys.exit(0 if fails == 0 else 1)
