# v0.2 plan: parity

Status: draft, 2026-12-25. v0.1.0 is released (`PLAN.md`). A bare § number refers to `DESIGN.md`,
and "spec §x" to `SPEC.md`.

## Goal

An app can move its property tests from kiri_check, glados or hegel(test) to sheriff and lose
nothing: every feature it used has a sheriff equivalent that does at least as much. That's what
the app integration needs. Lean proofs (stream C in `PLAN.md`) stay an extra, after parity.

The comparison is against kiri_check 1.4.0, glados 1.1.7 and hegeltest 0.12.0, from their
published code (2026-12-24). sheriff already matches or beats them on random properties, the
core generators, shrinking, seeds, edge-case bias, stateful testing, and statistics, and adds
reproduce strings, health checks, JSON records, deputy and the skills.

## How the work runs

One ticket at a time, in the order below, each as one PR off `main`. A ticket that adds or
changes public API writes its part of spec §2 first, in the same PR, then the code, the tests,
the API sheet (`sheriff/skills/sheriff-write-properties/references/api.md`) and the CHANGELOG.
Export only what works (D33).

Between releases, `main` is `0.2.0-dev` and `deputy init` pins sheriff at `main`, so a deputy
from `main` adds the sheriff from `main` with the same version. The release commit switches the
default to its tag, as v0.1.0 did.

## Tickets

| # | Ticket | Parity with | Done when |
|---|---|---|---|
| P1 | **More generators:** `dateTimes`, `durations`, `bigInts`, `uris`, `bytes`, `runes`, and full-Unicode `strings` and `characters` | kiri_check (`dateTime`, `duration`, `uri`, `binary`, `runes`, the UTF-8 default of `string`), glados (`dateTime`, `duration`, `bigInt`) | Each is exported, specified in spec §2.4, in the API sheet, and tested for its bounds, edge cases, shrinking and replay on the VM. |
| P2 | **Ready-made variants:** whatever glados's named shortcuts give that a bound can't say as clearly: fixed-width integers (`int8`–`uint32`, `int64`), named alphabets (letters, digits, lowercase, uppercase), and non-empty collections | glados (`positiveInt`, `int8`, `letters`, `nonEmptyList`, …), kiri_check (`nonEmpty`, `CharacterSet`) | The glados and kiri_check shortcuts each map to one sheriff call, listed in a migration table in the sheriff README. |
| P3 | **Hooks and sampling:** `Generator.example()` outside a test; per-case `setUp`/`tearDown`; `onFailure`-style callbacks; a way to turn shrinking off or bound it per property | kiri_check (`example()`, `setUp`, `tearDown`, `onGenerate`, `onShrink`, `onFalsify`, `ShrinkingPolicy`, `ignoreFalsify`) | Each kiri_check option has a sheriff equivalent or a documented reason it isn't needed (for example, setup in the body). |
| P4 | **Exhaustive mode** (A12, spec §3.6): the exhaust phase for bounded generators and the **exhaustive** verdict | kiri_check (`GenerationPolicy.exhaustive` and `auto`) | `exhaustive:` works on `property` and `forAll1`–`forAll4`, `Phase.exhaust` is exported, and the wording follows spec §4.3. |
| P5 | **Generators by type:** a glados-style `any<T>()` registry (settles the open question in §11; D42 names it `generatorFor<T>()`) | glados (`any`, `Any.setDefault`) | A design decision in §10 first. Then, if adopted, `forAll` without explicit generators for registered types. |
| P6 | **hegel's extras:** the failure database (behind a conditional import, §2), `target`, `deadline`, explicit examples | hegeltest | Each from spec §2.2 and §2.3, with the wording and records they need. |
| P7 | **Laws, stateful exhaustive and swarm testing** (A13–A15) | kiri_check (stateful traversal), Hypothesis | As their `PLAN.md` tickets say. |
| P8 | **The app integration:** move a real app's kiri_check or glados tests to sheriff, and `sheriff_flutter` if widget tests need it (D16) | — | The app's tests run on sheriff with nothing dropped, and the gaps found are filed as tickets. |
| X1 | **Lean proofs** (stream C, spec §7), an extra after parity | — | As stream C in `PLAN.md` says. |

Not planned unless the integration needs it: kiri_check's `nominalDateTime` (impossible dates
such as February 30) and its `timezone` locations, which would add a dependency to sheriff. P1's
`dateTimes` draws UTC instants, and can return them as local time.

## The gaps P8 found

The connect migration's notes, checked one by one on 2026-12-27. The sheriff ones go into 0.3; the
deputy ones change the lock file and the CLI.

| # | Gap | Valid? | What changes |
|---|---|---|---|
| G1 | `deputy verify <file>` stops with exit 3 when a locked property in another file has an interpolated name (`'$name …'` in a loop) | yes | The lock finds a property by name, then by a pattern built from the interpolated string and the line it ran from, then by the locked line (D45) |
| G2 | A failing `checkProperty` locks its whole file | yes | The lock holds the enclosing `test`/`testWidgets` (D45) |
| G3 | The fingerprint misses helpers in other files, and an added import invalidates every lock in the file | yes | Fingerprint version 2 follows local imports to the declarations used and counts only the imports that give a used name (D45). Older entries are locked again when unchanged |
| G4 | `deputy.lock` is ignored by a `*.lock` rule in `.gitignore` | yes | `deputy init` adds `!deputy.lock`; `deputy doctor` checks it |
| G5 | No way to say a failure is the property's mistake | yes | `deputy triage <id> bug\|wrong-property <reason>`, shown in the report; clearing still needs `approve` or a fix (D46) |
| G6 | `deputy init` at a workspace root sets up the wrong package | yes | A coded error, `package.workspace_root`, lists the members and the command to run in one |
| G7 | `deputy doctor` exits 4 on the git check though verifying doesn't need git | yes | `deputy doctor --for verify` checks only what `verify` needs |
| G8 | A stateful property passes though an action never ran, or never came out the way the checks need (every submit refused) | yes | Per-action counts in the record and the verbose report; `outcome:` and `cover:` on `action()`, with a health check; a health check for an action whose precondition is never true; warnings for one-outcome actions, which deputy passes on (D48) |
| G9 | A postcondition can't see the SUT | yes | Postconditions take `(model, sut, args, result)` (D47), a breaking change from 0.2 |
| G10 | Flutter's `Action` clashes with sheriff's | yes | `package:sheriff/flutter.dart` hides `Action` and names it `StatefulAction` (D38) |
| G11 | No fake clock for code that waits | yes | A README recipe with `fake_async` now; F1 below for built-in support |
| G12 | No local calendar days, money amounts or Arabic-Indic and Persian digits | yes | `dates`, `decimals(scale: 2)`, `Alphabet.arabicIndicDigits` and `Alphabet.persianDigits`, and a README recipe for running under other time zones |
| G13 | A failing explicit example says too little | partly | The report already names the example and its values, and an example has no reproduce string because it is its own reproduction. The JSON record now says which example failed (`failure.example`) |
| G14 | The JSON record has no published schema | no | It has one: `sheriff/doc/schema/record-1.schema.json`, linked from the README. Its new fields (G8, G13) are in it |

**F1: a fake clock.** Code that waits (debounce, retry, timeouts) makes a property slow or
flaky, and the README's `fake_async` recipe leaves the wiring to each test. To design: whether
sheriff depends on `fake_async` or the recipe stays enough; how it meets `testWidgets`, which
already runs the test in its own `FakeAsync`; whether time advances by itself after each step of
a `stateful` run; and a `t.elapse(duration)` that records the waits a case made so the report
shows them. Not before 0.3.

## Status

**2026-12-25:** the plan is drafted, and `main` moves to `0.2.0-dev`. P1 is next.

**2026-12-25, later:** P1 is in review. Its six generators and `unicode: true` pass on the VM
and on Chrome. Unbounded `bigInts` needed a shrink-friendly encoding: a failure that holds below
2^53 shrinks to the exact smallest value, and one past it to the smallest failing bit length,
because an `int` choice holds at most 64 bits (spec §2.4). P2 is next.

**2026-12-25, evening:** P1 merged into `plan-0.2` after #4 had gone to `main`, so it reaches
`main` through #6. The app integration is the Retail package in the connect repo, whose kiri_check
tests use `property`/`forAll`, `combine2`–`combine8`, `CharacterSet`, `list(unique: true)`,
`example()` inside `testWidgets`, and one `runBehavior`. That sets the order for the demo on
2026-12-28: P2, then P3 with a way to run a property inside `testWidgets` (so widget-bound
properties shrink, which kiri_check's `example()` can't), then the migration (P8), then P4, P5 and
the stateful part of P7. P6 and the rest of P7 come after parity.

**2026-12-25, night:** P2 is in review (#7). P3 is built on top of it: `checkProperty` runs a
property inside `testWidgets` and shrinks there (checked under `flutter test` by
`tool/flutter_compat.sh`), and `Generator.example()` draws outside a property. The hooks are D41.
Next: the migration (P8) on a branch of the connect repo, then P4.

**2026-12-26:** P3 merged (#8). The connect Retail suite runs on sheriff in a local worktree:
60 passing and 22 skipped, as under kiri_check, in the same time. Un-skipped, sheriff shrinks 20
of the 22 known bugs to small cases (the transfer form's behaviour to 2 steps), and the mapper
properties now shrink inside `testWidgets`. The other 2 need rare inputs that this seed missed
and other seeds find. P4 is in review: the exhaust phase walks the choice tree (D22) with
representative sets (D23), gives the exhaustive verdict, and falls back to random cases with a
coverage estimate when the budget runs out. Next: P5, then stateful exhaustive (P7's part).

**2026-12-26, later:** P4 merged (#9). P5 is in review with the last kiri_check gap: kiri_check's
"traversal" turned out to be its random command generation, which `stateful` already covers, so
its stateful parity needs only `Initialize` and `Finalize`, now `initialActions` and
`finalActions`. With these, every kiri_check and glados feature in the README's migration table
has a sheriff call. Stateful exhaustive search (A14) moves to the extras with the rest of P7.

**2026-12-26, evening:** P5 merged (#10): kiri_check and glados parity is done, and the connect
app runs on it. P6 is in review: explicit examples (D43), `deadline`, `target` and the failure
database. Next: P7 (laws, stateful exhaustive, swarm), then X1.

**2026-12-26, night:** P7 is in review: `law1`–`law4` and `assume` (A13), stateful exhaustive
search with states merged by model (A14), and swarm testing (A15). Every name in spec §2 is now
exported. Left: X1 (Lean proofs, stream C).

**2026-12-27:** v0.2.0 is released, with P1–P7 and the README fixes (#13). `deputy init` pins
sheriff at `v0.2.0`. P8's migration of the connect Retail suite runs on it, though it is still a
local branch of the connect repo, and its gaps aren't filed yet. Left: X1 (Lean proofs, stream C).

**2026-12-27, later:** P8's gaps are filed above as G1–G14 and checked: twelve are valid, one is
partly valid and one isn't. The deputy fixes (G1–G7) and the sheriff ones (G8–G13) are in review
on two branches. The fake clock is F1. Left: X1 (Lean proofs, stream C).

**2026-12-27, evening:** v0.3.0 is released, with the fixes for G1–G13 (#15, #16, #17): the
lock and setup fixes in deputy, and in sheriff postconditions that get the SUT, typed results,
`outcome:` and `cover:` on actions with the reach health checks, `package:sheriff/flutter.dart`
and the new generators. It is 0.3.0, not 0.2.1, because stateful properties need changes
(spec §2.5, the sheriff CHANGELOG). `deputy init` pins sheriff at `v0.3.0`. Left: F1 (a fake
clock) and X1 (Lean proofs, stream C).

**2026-12-28:** X1 is in review: stream C's C1–C7. `deputy prove` proves laws with Lean 4 (the
pinned `proofs/` project, the law-subset parser, the translator, the gate, the model server with
the refinement and translation check, agent rounds with proposals, and `proofs/deputy.lock`), and
`deputy verify --proofs` checks the proven laws later (D50–D54). The cart's discount law is proven
in `examples/cart/proofs/`, and CI's new `proofs` job checks it. Left: F1 (a fake clock).
