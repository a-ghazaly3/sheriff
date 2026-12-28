// Laws built by hand, as the parser would build them from Dart (spec §7.1),
// for the translator's and the gate's tests.
import 'package:deputy/src/prove/law.dart';

const _int = IntType();
const _bool = BoolType();
const promo = EnumType('Promo', ['none', 'half'], library: 'lib/cart.dart');

const applyDiscount = ModelFunction(
  name: 'applyDiscount',
  library: 'lib/discount.dart',
  parameters: [_int, _int],
  returns: _int,
  sourceHash: 'd1',
);

const applyPromo = ModelFunction(
  name: 'applyPromo',
  library: 'lib/cart.dart',
  parameters: [_int, promo],
  returns: _int,
  sourceHash: 'p1',
);

LawParameter _param(String name, LawType type, String generator) =>
    LawParameter(
      name: name,
      type: type,
      generatorSource: generator,
      generatorPortable: true,
    );

Law _law(
  String name, {
  required List<LawParameter> parameters,
  List<Sourced<LawExpr>> assumptions = const [],
  List<LawLocal> locals = const [],
  required LawExpr result,
  List<ModelFunction> models = const [],
  String? id,
}) => Law(
  id: id ?? name.replaceAll(' ', '_'),
  name: name,
  file: 'test/laws_test.dart',
  line: 10,
  parameters: parameters,
  assumptions: assumptions,
  locals: locals,
  result: Sourced(result, '…'),
  models: models,
  lawHash: 'h',
  imports: const [],
);

Sourced<LawExpr> _s(LawExpr e) => Sourced(e, '…');

const _subtotal = Reference('subtotal', _int);
const _discount = Reference('discount', _int);

/// `assume(discount >= 0); assume(subtotal >= 0);
/// return applyDiscount(subtotal, discount) <= subtotal;`
Law discountLaw({bool assumeSubtotal = true}) => _law(
  'discount never raises',
  parameters: [
    _param('subtotal', _int, 'integers()'),
    _param('discount', _int, 'integers(min: 0)'),
  ],
  assumptions: [
    _s(const Binary(BinaryOp.greaterOrEqual, _discount, IntLiteral(0))),
    if (assumeSubtotal)
      _s(const Binary(BinaryOp.greaterOrEqual, _subtotal, IntLiteral(0))),
  ],
  result: const Binary(
    BinaryOp.lessOrEqual,
    Call(applyDiscount, [_subtotal, _discount]),
    _subtotal,
  ),
  models: const [applyDiscount],
);

/// The five laws of the translator's golden test (spec §7.3), between them
/// using every construct of the subset.
List<Law> goldenLaws() {
  const price = Reference('price', _int);
  const code = Reference('code', promo);
  const ok = Reference('ok', _bool);
  const a = Reference('a', _int);
  const b = Reference('b', _int);
  const r = Reference('r', _int);
  const flag = Reference('flag', _bool);
  const at = Reference('at', _int);
  const half = Reference('half', _int);
  return [
    discountLaw(),
    // assume(code == Promo.none); final ok = price >= 0;
    // return ok ? applyPromo(price, code) == price : true;
    _law(
      'no promo keeps the price',
      parameters: [
        _param('price', _int, 'integers()'),
        _param('code', promo, 'enums(Promo.values)'),
      ],
      assumptions: [
        _s(const Binary(BinaryOp.equal, code, EnumValue(promo, 'none'))),
      ],
      locals: [
        const LawLocal(
          'ok',
          Binary(BinaryOp.greaterOrEqual, price, IntLiteral(0)),
          'final ok = price >= 0;',
        ),
      ],
      result: const Conditional(
        ok,
        Binary(BinaryOp.equal, Call(applyPromo, [price, code]), price),
        BoolLiteral(true),
      ),
      models: const [applyPromo],
    ),
    // assume(b > 0); final r = a % b; return 0 <= r && r < b;
    _law(
      'mod stays in range',
      parameters: [
        _param('a', _int, 'integers()'),
        _param('b', _int, 'integers()'),
      ],
      assumptions: [_s(const Binary(BinaryOp.greater, b, IntLiteral(0)))],
      locals: [
        const LawLocal('r', Binary(BinaryOp.modulo, a, b), 'final r = a % b;'),
      ],
      result: const Binary(
        BinaryOp.and,
        Binary(BinaryOp.lessOrEqual, IntLiteral(0), r),
        Binary(BinaryOp.less, r, b),
      ),
    ),
    // (flag) => !!flag == flag || false
    _law(
      'double negation',
      parameters: [_param('flag', _bool, 'booleans()')],
      result: const Binary(
        BinaryOp.or,
        Binary(
          BinaryOp.equal,
          Unary(UnaryOp.not, Unary(UnaryOp.not, flag)),
          flag,
        ),
        BoolLiteral(false),
      ),
    ),
    // (at) { final half = at ~/ 2;
    //   return half != -9223372036854775808 || -at * 1 - 1 < 0; }
    _law(
      'halving never reaches the smallest int',
      id: 'by',
      parameters: [_param('at', _int, 'integers()')],
      locals: [
        const LawLocal(
          'half',
          Binary(BinaryOp.divide, at, IntLiteral(2)),
          'final half = at ~/ 2;',
        ),
      ],
      result: const Binary(
        BinaryOp.or,
        Binary(BinaryOp.notEqual, half, IntLiteral(-9223372036854775808)),
        Binary(
          BinaryOp.less,
          Binary(
            BinaryOp.subtract,
            Binary(BinaryOp.multiply, Unary(UnaryOp.negate, at), IntLiteral(1)),
            IntLiteral(1),
          ),
          IntLiteral(0),
        ),
      ),
    ),
  ];
}

/// Hand-written models and proofs for [goldenLaws], by path under
/// `proofs/`.
const modelsAndProofs = {
  'Models/Discount.lean': '''
namespace Models.Discount
def applyDiscount (subtotal discount : Int64) : Int64 :=
  if discount ≤ 0 then subtotal else subtotal - discount
end Models.Discount
''',
  'Models/Cart.lean': '''
import Generated.Types
namespace Models.Cart
def applyPromo (price : Int64) : Types.Promo → Int64
  | .none => price
  | .half => price / 2
end Models.Cart
''',
  'Proofs/DiscountNeverRaises.lean': '''
import Generated.Statements
import Models.Discount
theorem Proofs.discount_never_raises :
    Statement.discount_never_raises Models.Discount.applyDiscount := by
  intro subtotal discount h
  simp [Assume.discount_never_raises, Check.discount_never_raises,
    Models.Discount.applyDiscount] at *
  split <;> grind
''',
  'Proofs/NoPromoKeepsThePrice.lean': '''
import Generated.Statements
import Models.Cart
theorem Proofs.no_promo_keeps_the_price :
    Statement.no_promo_keeps_the_price Models.Cart.applyPromo := by
  intro price code h
  simp [Assume.no_promo_keeps_the_price] at h
  subst h
  simp [Check.no_promo_keeps_the_price, Models.Cart.applyPromo]
''',
  'Proofs/ModStaysInRange.lean': '''
import Generated.Statements
theorem Proofs.mod_stays_in_range : Statement.mod_stays_in_range := by
  intro a b h
  sorry
''',
  'Proofs/DoubleNegation.lean': '''
import Generated.Statements
theorem Proofs.double_negation : Statement.double_negation := by
  intro flag _
  cases flag <;> rfl
''',
  'Proofs/By.lean': '''
import Generated.Statements
theorem Proofs.«by» : Statement.«by» := by
  intro x _
  sorry
''',
};
