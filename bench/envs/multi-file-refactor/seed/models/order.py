from user import User

class Order:
    def __init__(self, user: User, items: list):
        self.user = user
        self.items = items
    def total(self) -> float:
        return sum(i.price for i in self.items)
