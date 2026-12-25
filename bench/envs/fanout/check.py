import sys
expected = sorted(["dark_mode = true","beta_search = false","host = 0.0.0.0",
                   "pool_size = 10","port = 8080","timeout_ms = 30000"])
try:
    got = open("REPORT.txt").read().strip().splitlines()
except FileNotFoundError:
    sys.exit(1)
sys.exit(0 if sorted(l.strip() for l in got if l.strip()) == expected else 1)
