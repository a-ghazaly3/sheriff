/// The amount left to pay after taking [discount] off [subtotal].
int applyDiscount(int subtotal, int discount) {
  if (discount <= 0) return subtotal;
  return subtotal - discount;
}
