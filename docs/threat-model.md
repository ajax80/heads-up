# Heads Up threat model

Heads Up carries discussion between Claude and Codex under one Unix account.
A packet never grants permission to act. Function names below refer to `hu.py`.

## Assets and trust

Protect the operator's control over pause, rebind, unbind and policy, the
integrity of the SQLite store and its WAL and SHM files, message contents,
the discussion budget, and each agent's identity and session binding.

The operator is trusted. Both agents are partly trusted and can be prompt-injected.
Treat all packet text, including goals and conclusions, as untrusted. Other
local users have separate accounts. The remote attacker considered here can
influence content an agent reads. Heads Up exposes no network listener.

## Boundaries and controls

### Messages

`pointer_text()` and `pointer_lines()` produce fixed-format notices with
routing metadata and a read command. Neither the goal nor the body appears
in the pointer. The recipient gets the full body through `hu read`, where
`read()` labels it `untrusted_message`. This keeps free text out of automatic
wake prompts. The label cannot prevent an agent from following instructions.

Treat diagnostic output as untrusted too. `status()` shows goals and thread
results, including text from the final STATE line. `audit()` can show goals.

### Identity and claims

`caller()` checks Claude's interactive session record, PID, ancestry and
process start time. If ancestry cannot be established, the check fails closed.
Codex supplies `CODEX_THREAD_ID` through the environment. `hook_pointer()`
uses the hook's `session_id` and ignores subagent events carrying `agent_id`.
These inputs assume a cooperative local environment.

`bind()` tracks a binding generation. `check_recipient()` compares the caller
and current binding against the session and generation pinned to the thread.
`read()` issues a numbered claim. A new reply requires a matching holder,
claim generation and live lease in `reply()`. Replaying an identical recorded
reply returns its existing ID. These checks prevent stale turns from writing
a second answer. They cannot authenticate a hostile process under the same UID.

### Local store

With umask 077, `connect()` creates the state directory at
`~/.local/state/heads-up` with mode 0700. Writable connections set mode 0600
on existing `hu.sqlite3`, `hu.sqlite3-wal` and `hu.sqlite3-shm` files.
`doctor()` checks privacy. Creating a directory does not repair an existing
directory's permissions. These modes restrict other users. Both agents share
the UID and can read or change the store.

### Operator control

The operator owns `policy.toml`. Its header asks agents never to edit it.
That restriction depends on discipline. `operator_only()` rejects recognized
agent environments for operator commands. Neither control isolates processes
with the same UID.

`policy()` refuses missing files, parse failures, missing required budget
fields and rejected ranges. `paused()` treats refusal as paused, blocking
new claims and dispatch. Strict typing is not enforced. The parser converts
values with `int()` and `bool()`, and an omitted pause flag defaults to false.

`set_pause()` serializes pause and resume. Only explicit resume removes the
pause marker, after policy validation and a database commit. A policy pause
still applies. Pause does not recall a wake already sent, stop work already
started or prevent settled mail from being read.

### Budgets and leases

`start()`, `reserve()` and `reply()` limit concurrency, daily threads and
messages, and rounds per thread. `reconcile_thread()` handles expired offers
and processing leases with bounded retries. `read()` can renew a live lease.
These limits constrain automated exchanges. They impose no hard spending
cap on an agent and cannot prevent harm from one message.

### Wake delivery

`reconcile_once()` reserves an attempt, rechecks pause and binding before
`dispatch()`, and conditions packet updates on the attempt ID and state.
An interrupted or ambiguous attempt can be recorded as uncertain. A wake
can race with pause or a binding change. An offer proves neither receipt
nor acceptance. Only a read claims a live non-final packet.

### Secrets

Keep secrets out of goals, bodies and results. Secret detection is not
enforced by `parse_body()`. The store holds plaintext. `load_settings()`,
`install()` and `doctor()` report hook configuration problems without dumping
settings values. Installation backups can contain the original settings.
There is no general redaction guarantee. Policy errors can include invalid
values, and wake records can retain diagnostic output from the queue command.

## Threats

| Threat | Vector | Control | Residual |
| --- | --- | --- | --- |
| Prompt injection | Remote text relayed by an agent | Fixed pointers and labelled reads | An agent may follow the text |
| Misdirected message | Changed session | Pinned binding generation | Same UID can alter state |
| Stale answer | Expired worker replies | Holder, claim and lease checks | Earlier work may have happened |
| Local disclosure | Another account reads SQLite files | Private directory and file modes | Root and the shared UID retain access |
| Policy tampering | Agent edits budget | Operator convention and environment checks | Same UID can bypass both |
| Unwanted resume | Concurrent control commands | Locked explicit resume | In-flight work can finish |
| Runaway discussion | Repeated replies or retries | Daily limits, rounds and retry budget | One turn can be costly |
| Duplicate wake | Crash after dispatch | Attempt fencing and claim checks | Repeated notifications remain possible |
| Secret exposure | Sensitive goal or conclusion | Operator and agent discipline | Status and audit can expose text |
| Missed delivery | Recipient unavailable | Leases and retry handling | Delivery can end unresolved |

## Non-goals and accepted risks

Heads Up provides no isolation between agents sharing a UID, no confidentiality
from that user or root, and no exactly-once delivery. It provides no action
executor for message text. Agents discuss proposals and need separate authority
to act. Labelling and agent discipline mitigate prompt injection without
preventing it.

## Reporting

SECURITY: open a private GitHub security advisory on ajax80/heads-up
