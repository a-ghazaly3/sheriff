enum Promo { none, half, free }

/// What [promo] takes off [price].
int promoOff(Promo promo, int price) => switch (promo) {
  Promo.none => 0,
  Promo.half => price ~/ 2,
  Promo.free => price,
};

/// The promo a code names.
Promo promoFor(bool member) => member ? Promo.half : Promo.none;
