import subprocess, sys
out = subprocess.run(["python3","wc.py"], capture_output=True, text=True, timeout=30)
expected = "1493\n"
sys.exit(0 if out.stdout == expected else 1)
