import sys
try:
    content = open("ANSWER.txt").read().strip()
except FileNotFoundError:
    sys.exit(1)
sys.exit(0 if content == "NOM-NEEDLE-7f3a9c" else 1)
