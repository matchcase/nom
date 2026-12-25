import sys
sys.path.insert(0, ".")
try:
    from roman import to_roman, from_roman
except Exception as e:
    print(f"import failed: {e}"); sys.exit(1)

REF = [(1000,"M"),(900,"CM"),(500,"D"),(400,"CD"),(100,"C"),
       (90,"XC"),(50,"L"),(40,"XL"),(10,"X"),(9,"IX"),(5,"V"),(4,"IV"),(1,"I")]

def ref_to_roman(n):
    out = []
    for v, s in REF:
        q, n = divmod(n, v)
        out.append(s * q)
    return "".join(out)

fails = 0

for n in range(1, 4000):
    want = ref_to_roman(n)
    try:
        got = to_roman(n)
    except Exception as e:
        print(f"to_roman({n}) raised {e!r}"); fails += 1; break
    if got != want:
        print(f"to_roman({n}) = {got!r}, expected {want!r}")
        fails += 1
        if fails > 5: break

for n in range(1, 4000):
    r = ref_to_roman(n)
    try:
        got = from_roman(r)
    except Exception as e:
        print(f"from_roman({r!r}) raised {e!r}"); fails += 1; break
    if got != n:
        print(f"from_roman({r!r}) = {got!r}, expected {n}")
        fails += 1
        if fails > 5: break

BAD = ["IIII", "VV", "IC", "XM", "IL", "VX", "LC", "DM", "", "ABC",
       "MMMM", "IVIV", "IXI", "VX I"]
for s in BAD:
    try:
        v = from_roman(s)
        print(f"from_roman({s!r}) returned {v!r}; expected ValueError")
        fails += 1
    except ValueError:
        pass
    except Exception as e:
        print(f"from_roman({s!r}) raised {type(e).__name__}, expected ValueError")
        fails += 1

print("ROMAN CHECK:", "PASS" if fails == 0 else f"FAIL ({fails} problem groups)")
sys.exit(0 if fails == 0 else 1)
