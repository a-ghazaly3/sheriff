import Generated.Statements
import Models.Discount

/-
With `discount` and `subtotal` both at least 0, `subtotal - discount` can't
wrap, so it is at most `subtotal`. Without `subtotal >= 0` it can: at the
smallest Int64, subtracting 1 wraps to the largest.
-/
theorem Proofs.applydiscount_a_discount_never_raises_the_amount_to_pay :
    Statement.applydiscount_a_discount_never_raises_the_amount_to_pay
      Models.Discount.applyDiscount := by
  intro subtotal discount h
  simp [Assume.applydiscount_a_discount_never_raises_the_amount_to_pay,
    Check.applydiscount_a_discount_never_raises_the_amount_to_pay,
    Models.Discount.applyDiscount] at *
  split <;> grind
