import subprocess, sys
out = subprocess.run(["python3", "fizzbuzz.py"], capture_output=True, text=True, timeout=30)
expected = "".join(
    "FizzBuzz\n" if i % 15 == 0 else
    "Fizz\n" if i % 3 == 0 else
    "Buzz\n" if i % 5 == 0 else
    f"{i}\n"
    for i in range(1, 21))
sys.exit(0 if out.stdout == expected else 1)
