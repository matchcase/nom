from models.order import Order
from services.notification import notify_user

def process(order):
    notify_user(order.user)
    return order.total()
