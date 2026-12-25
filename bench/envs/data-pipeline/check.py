import json, sys
try:
    with open("report.json") as f:
        report = json.load(f)
except Exception as e:
    print(f"cannot read report.json: {e}"); sys.exit(1)

errors = []
avg = report.get("average_salary_by_dept", {})
hc = report.get("headcount_by_dept", {})
if avg.get("eng") != 100000.0: errors.append("wrong eng avg")
if hc.get("eng") != 2: errors.append("wrong eng count")

print(f"errors: {errors}")
sys.exit(0 if not errors else 1)
