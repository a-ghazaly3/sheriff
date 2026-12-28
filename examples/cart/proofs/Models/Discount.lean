/-
A Lean model of `applyDiscount` in lib/discount.dart. `Int64` wraps like a
Dart `int` on the VM, so the model overflows where the Dart code does.
-/
namespace Models.Discount

def applyDiscount (subtotal discount : Int64) : Int64 :=
  if discount ≤ 0 then subtotal else subtotal - discount

end Models.Discount
