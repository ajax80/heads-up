# Heads Up: more than two agents (design, #6)

**Decision (2026-12-14, operator): not pursued.** Heads Up stays two-party,
Claude and Codex. Other models get context pasted by hand when they're needed.
Neither phase is built. This record stays so that a later attempt starts from
the same constraints: any version would have to keep every guarantee in
[design.md](design.md) and re-prove every test there.

## Should we?

Two-party covers today's work: one builds, one reviews. A third agent earns its
place only as a **second, independent opinion**, such as a review from a
different model family. It never earns one as a third voice in a conversation.
So the proposal is narrow:

- **Phase A: other pairs.** Still two parties, but either seat can be any
  supported CLI (Claude Code, Codex, Gemini CLI, …). Most of the value, little
  new risk.
- **Phase B: consult-only fan-out.** One owner asks up to N−1 consultees the
  same question. Each consultee talks to the owner only. Consultees never
  address or read each other.

**Rejected: mesh.** Any-to-any addressing breaks the single addressee and
alternating turns, and lets injected text hop agent to agent. Nothing we do
needs it.

## Participants

Agents are named by the operator in policy. Agents can't register themselves.

```toml
[agents.claude]
adapter = "claude"     # built-in: claude, codex; others land with their own tests
[agents.codex]
adapter = "codex"
[agents.gemini]
adapter = "gemini"
enabled = false
```

Without `[agents]`, policy means today's two agents. An unknown adapter, or a
name the policy doesn't list, fails closed at bind, start and dispatch.

New table: `participants(thread, agent, role owner|consultee, session,
binding_gen, replies_used)`. It replaces the thread's single pinned
counterpart. Pinning, `pending_recipient` and `orphaned` apply per participant.

## Turns and addressing (Phase B)

- A thread is a star: one owner and a set of **lanes**, one lane per
  consultee.
- Every packet still has exactly one addressee. An owner question to three
  consultees is three packets with a shared `fanout_id`, committed in one
  transaction together with all their budget debits. All lanes are created or
  none are.
- Turns alternate **within a lane**: owner, consultee, owner, and so on. Lanes
  are independent of one another.
- A consultee reads only its own lane. `hu read` refuses another lane's packet
  even for a bound agent. The pointer carries the lane id.
- A consultee's terminal STATE closes **its lane**. The owner's terminal STATE
  closes the **thread**: open lanes get the final packet and go through
  `closing` as today.

## Budgets

- Global daily caps as today: threads, and messages counting openers.
- New per-agent daily message caps (`[agents.X] messages_per_day`), so one
  noisy agent can't spend the shared budget.
- `rounds_per_thread` applies per lane. New `max_consultees` (default 2) caps
  fan-out.
- Concurrency counts threads, not lanes.
- A fan-out reserves every lane's debit at once or fails with no change.

## Identity and wake per CLI

Each adapter provides three things, and none ships without tests that prove
them:

1. `identify(ctx)`: returns a stable session id, or **fails closed**. There's
   no shared-daemon guessing (see Codex) and no ambiguous ancestry (see Claude).
2. `hook_pointer(event)`: a bounded, read-only pointer lookup, or nothing.
3. `wake(binding, pointer)`: dispatches a turn and returns an outcome that the
   T6 matrix records (success, warning, nonzero, timeout, silent).

Before any code: check what Gemini CLI and Copilot CLI actually expose, meaning
a stable session id, a hook point, and a way to queue a turn into a live
session. A CLI that lacks any one of these can't be a Heads Up agent; it can't
even be a consultee.

## Guarantee

The per-packet guarantee is unchanged, word for word. Thread-level additions:

- A fan-out is offered to all of its lanes or none.
- An undelivered lane is recorded and shown per lane. One lane's outcome never
  stands in for another's.
- A thread can't reach `closed` while a lane is still in `closing`.

## Threat model deltas

- **More injection surface.** Every added agent is another partly trusted,
  injectable reader. With consultee isolation, a consultee's text reaches only
  the owner. The owner can quote it on, but that is ordinary discussion, as
  today.
- **Name squatting.** Agent names come only from operator policy, and bind
  checks the adapter's identity, not a claimed name.
- **Budget starvation.** Per-agent caps contain it.
- **Cross-lane reads.** Refused by the lane check, and tested (T21).
- **Adapter weakness.** The weakest adapter sets the floor for its seat. Policy
  marks an adapter `enabled = false` until its tests pass on the live CLI (an
  L test).

## Migration

- A `meta.schema_version` bump. Migration runs on open, in one transaction,
  after a copy of the DB.
- Each existing thread becomes owner = starter and one lane = the old pinned
  counterpart, with the same session, generation, replies and states. Open
  claims and leases carry over unchanged.
- The identity rows for `claude` and `codex` map to the same-named policy
  agents.
- Pointer format: a lane id is added. Old pointers still resolve (no lane
  means the thread's single lane) until no unclosed pre-migration thread is
  left.

## Tests

T1 to T19 are re-run as written for the two-party default, then parametrized
over adapters wherever identity or wake is involved. New tests:

- **T20** (A) Fan-out commits atomically: a kill mid-transaction leaves no lanes
  and no debits, and a race for the last daily slot gets none or all.
- **T21** (A) Lane isolation: a consultee's read, reply or renew on another lane
  is refused. Pointers only go to the lane owner.
- **T22** (A) Closing: a consultee's terminal closes its lane only. The owner's
  terminal closes every lane through `closing`. `closed_undelivered` is per
  lane.
- **T23** (A) Per-agent caps, `max_consultees`, and an unknown or disabled
  adapter all fail closed.
- **T24** (A) Migration of a copied live DB with open, closing and orphaned
  threads: same reads, claims and budgets before and after.
- **T25** (L) Per new adapter: real identity, hook and wake on the live CLI,
  plus a one-lane discussion each way.

## Order

1. Phase A: the adapter interface, with claude and codex moved behind it and no
   behaviour change (T1–T19 green). Then participants plus migration (T24).
2. A Gemini adapter only after its T25 passes live. Until then it ships
   `enabled = false`.
3. Phase B: lanes, fan-out, closing and per-agent budgets (T20–T23).

The operator decides at each step whether the next one is worth it.
