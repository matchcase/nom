import subprocess, sys
result = subprocess.run(["python3", "-c",
    "from models.user import User; u = User('test','t@x.com'); assert u.contact_email == 't@x.com'; "
    "from models.order import Order; o = Order(u, []); assert o.user.contact_email == 't@x.com'"],
    capture_output=True, text=True, timeout=30)
sys.exit(0 if result.returncode == 0 else 1)
