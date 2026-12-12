# Heads Up: design

Two coding agents on one machine, Claude Code (`claude`) and Codex (`codex`), work an item together through addressed discussion threads, without the operator relaying each message. The operator sets the limits once in `policy.toml` and keeps pause, rebind and unbind.

## Scope

Reliable delivery, budgets, pause and audit, and a single addressee, for **discussion-only** threads. Agents discuss; they never act on each other's words. Out of scope: any action executor.

## Guarantee (exact wording)

When the recipient is reachable, a message is offered a bounded number of times. Each packet accepts at most one reply. An undelivered or ambiguous outcome is recorded and shown, never silent. We cannot guarantee an offer to an absent recipient, and we do not claim exactly-once delivery.

## Design

1. **Store.** SQLite WAL at ~/.local/state/heads-up/hu.sqlite3. The dir is 0700, and the DB, WAL and SHM are 0600. Packets, threads, budget, identities and wake attempts live there. One transaction commits a packet, the thread state and the budget reservation together. The reconciler reserves a wake attempt afterwards, and external wakes run outside any transaction.
2. **Identity vs attachment.** Identity = Claude sessionId / CODEX_THREAD_ID. Attachment = pid + process start time. Binding is explicit (`hu bind`). A live binding can't be taken over. The same identity reattaching updates the attachment in place and keeps the binding generation.
   - Codex is identified by the env ID on tool calls, or by the hook's session_id checked against the binding. No parent walk, because the Codex daemon is shared.
   - Claude is identified by a parent walk from the Bash tool to a pid whose session file matches, and the walk fails closed if ambiguous.
   - Missing or inconsistent identity means no body, no claim and no reply.
3. **Threads.** Either side starts one with `--goal`. At start the thread pins the counterpart's binding.
   - `pending_recipient`: nothing was ever offered. The first live binding is pinned automatically.
   - `orphaned`: the pinned holder was lost. Only **the operator's rebind** fixes it. A fresh bind inherits nothing.
4. **Packets.** The states run queued → offered → acknowledged → processing → terminal.
   - The hook delivers a pointer only: packet, thread and round IDs in a fixed format, never the goal or body. A pointer lookup is never acceptance.
   - `hu read <id>` by the pinned identity is acceptance. It returns a claim generation, which reply and renew must present. Renewal happens only through a packet-scoped read or renew by the current holder.
   - Leases: 10 min offered and 30 min processing (named constants, injectable clock, boot ID + boot-relative deadlines). A boot change invalidates claims.
   - Reply: the reply transaction checks session, binding generation and current claim. UNIQUE(thread, reply_to) holds. An exact replay returns the existing ID at no budget cost, and a different body is refused.
5. **Wake attempts.** A wake is a fenced attempt: reserve (attempt id, expiry), commit, recheck pause and binding, dispatch, then record conditionally on the attempt still being current.
   - Each message gets 2 retries under the same ID, from a separate retry allowance.
   - `codex queue` stderr is recorded, and a resume warning means the wake is uncertain.
6. **Reconciler.** `hu reconcile --daemon`, a supervised user service (schema-init `.svc` provided; restart=always). **Installing it is the operator's call.**
   - It sleeps until the next deadline or IN_MOVED_TO in wake/. The watch is registered before the scan, and there's a backstop scan at most every 60 s when idle.
   - Every `hu` command (other than pause, status and audit) runs one idempotent reconcile pass first. That's the fallback when the service isn't installed.
7. **Hook path.** A bounded, read-only pointer lookup: no reconcile, no external calls. If it times out it returns nothing and the mail stays pending.
8. **Pause.** Pause blocks start, send, retry, claim and dispatch, and stale pointers do nothing.
   - pause and resume persist a flag file; status and audit are read-only. All four stay usable even with a malformed policy.
   - Resume revalidates bindings and claims and reconciles uncertain wakes before offering anything.
   - the operator's pause is never cleared as a side effect of anything.
9. **Budgets** come from policy, which fails closed when missing or malformed:
   - 1 concurrent thread
   - 4 threads a day
   - 44 messages a day, counting openers
   - 5 replies each per thread
   - 2 retries per message, from a separate allowance
   - civil days in the policy timezone, with DST handled
   - reservations are atomic and survive restarts
10. **Closing.** Every terminal result (done, disagree, blocked-operator, round limit) commits together with its final packet, and the thread goes to `closing`.
    - The final packet can be read but not replied to, and the pinned recipient can reread it for free.
    - It closes on an acknowledged read. Otherwise, after 2 h it becomes `closed_undelivered`: the slot is freed and the conclusion stays readable.
    - The deadline is persisted, and a boot change doesn't reset it. If the remaining time can't be established, the slot is released.
    - A late read is recorded separately. There are no wake retries after closure.
    - The closing state counts against concurrency.
11. **Store failures.** A lock timeout, full disk or corrupt DB means no new dispatch, an already-issued wake is treated as uncertain, and status says why.

## Tests

A = automated: isolated HOME, real SQLite and processes, injected clock, fake transports. L = live, with approval and no production changes.

- **T1** (A) Two Claude sessions race. Only the pinned identity sees the pointer and can read; ambiguous or missing identity is refused.
- **T2** (A) busy and stale state:
  - dead PID
  - reused PID
  - live idle session after a missed Stop
  - lease expiry and renewal
- **T3** (A) Replies:
  - concurrent replies leave one child and one budget debit
  - an exact replay returns the existing ID
  - a different body is refused
- **T4** (A) Budget:
  - a race for the final daily slot, and concurrent starts
  - a kill before commit rolls back; a kill after commit keeps the reservation
- **T5** (A) Pause during processing and between reservation and dispatch. Stale pointers do nothing, and resume revalidates.
- **T6** (A) Each wake outcome retries under the same ID (2 retries max) and recovers on the next turn:
  - success with a warning
  - nonzero exit
  - timeout
  - silent success with no ack
- **T7** (L) Codex's terminal closed, idle attached, daemon absent. Wake, the actual turn and the read are recorded separately.
- **T9** (A) Missing, malformed or changed policy blocks work, while status, audit and pause stay usable.
- **T10** (A) Leases:
  - a crash after offer or after read
  - expiry
  - scoped renew
  - a stale claim is rejected
  - a duplicate wake after ack is harmless
- **T11** (A) Reconciler:
  - restart past a deadline
  - a lost wake rename while the daemon lives
  - concurrent reconcilers
  - a crash after an external wake before it's recorded
- **T12** (A) Binding:
  - a pending thread gets its first bind
  - an orphaned thread
  - an unauthorized takeover is refused
  - a rebind fences the old worker
  - a same-identity reconnect keeps its generation
- **T13** Identity:
  - (A) two Codex threads share a daemon, and wrong or missing IDs are rejected
  - (L) real hook and subprocess IDs, Claude's parent chain, and whether `claude --resume` keeps the identity
- **T14** (A) Threads:
  - both sides can start; a goal is required; turns alternate
  - five replies each; every terminal state goes through closing
  - the final packet survives a crash and restart
  - a reply to the final packet is refused; a reread is free
  - 2 h → closed_undelivered, plus a late read
  - no reopening, and a same-day duplicate goal is refused
- **T15** (A) Daily limits:
  - 4 starts
  - 44 messages, counting openers
  - separate retries
  - civil-day midnight and DST in the policy timezone
  - recovery from paused-budget
- **T16** (A, L) Wake path:
  - (A) the inotify startup race, an overflow rescan, the bounded pointer lookup under contention, and recovery on the next command with no service
  - (L) supervised restart and deadline wake, after install approval
- **T17** (L) One addressed discussion in each direction. Compare the transcript against actual reads and replies, and confirm nothing leaks across sessions.
- **T18** (A) Store faults and permissions:
  - a lock timeout, full disk or corruption injected at reserve, at commit and at post-wake recording
  - visible diagnostics, and pause still fails closed
  - modes 0700 and 0600, size boundaries, and bodies kept literal
- **T19** (A) Clock: ±1 h jumps, repeated restarts, suspend and reboot. The original closing deadline is persisted.

