-- Fixed by deputy (spec §7.3). The gate checks it is unchanged.

namespace Sheriff

/-- Dart's `~/` on 64-bit ints: division rounding toward zero. Lean's `Int64`
division rounds the same way, and wraps the same way for the smallest value
divided by -1. Dart throws on division by zero, where this is 0: the
translation check reports that difference. -/
def dartDiv (a b : Int64) : Int64 := a / b

/-- Dart's `%` on 64-bit ints: the remainder is never negative. Lean's `Int64`
`%` takes the dividend's sign, so a negative remainder moves up by `|b|`.
Dart throws on `% 0`, where this is the dividend. -/
def dartMod (a b : Int64) : Int64 :=
  let r := a % b
  if r < 0 then (if b < 0 then r - b else r + b) else r

end Sheriff
