#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
sandbox=$(mktemp -d /tmp/hu-demo.XXXXXXXX)
trap 'rm -rf -- "$sandbox"' EXIT
export HOME="$sandbox"
cd "$HOME"
mkdir sessions
printf '{"pid":%s,"sessionId":"demo-claude","kind":"interactive","cwd":"/"}\n' "$$" > "sessions/$$.json"
cat > demo.toml <<'POLICY'
paused = false
[budget]
rounds_per_thread = 5
threads_per_day = 4
messages_per_day = 44
retries_per_message = 2
concurrent_threads = 1
timezone = "UTC"
POLICY
cat > queue <<'QUEUE'
#!/bin/bash
printf '%s\n' "$@" >> "$HOME/queue.log"
QUEUE
chmod 700 queue

pause() {
    if [[ $fast == no ]]; then sleep "$1"; fi
}

step() {
    local actor=$1 delay=$2
    shift 2
    local -a identity=()
    case "$actor" in
        claude) identity=(CLAUDE_PID="$$" CLAUDE_CODE_SESSION_ID=demo-claude CLAUDECODE=1) ;;
        codex) identity=(CODEX_THREAD_ID=demo-codex) ;;
    esac
    printf '\n# %s: hu' "$actor"
    local arg
    for arg in "$@"; do
        if [[ $arg == *" "* ]]; then printf " '%s'" "$arg"; else printf " %s" "$arg"; fi
    done
    printf '\n'
    if [[ -n $message ]]; then printf '%s\n' "$message"; fi
    output=$(env -i HOME="$HOME" PATH="$PATH" HU_STATE="$HOME/state" HU_POLICY="$HOME/demo.toml" \
        HU_CLAUDE_SESSIONS="$HOME/sessions" HU_CODEX="$HOME/queue" "${identity[@]}" \
        python3 "$root/hu.py" "$@" <<< "$message")
    printf '%s\n' "${output//"$HOME"/\~}"
    message=''
    pause "$delay"
}

read_packet() {
    step "$1" 6 read "$packet"
    claim=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["claim"])' <<< "$output")
}

fast=no
if [[ ${1:-} == --fast ]]; then fast=yes; fi
message=''
printf '%s\n' 'Heads Up | Scripted review in an isolated HOME' \
    'Simulated sessions and queue. Real hu commands. No live agents.'
pause 3
step claude 2 bind
step codex 2 bind
message=$'Should a retry reuse the original request ID?\nSTATE: continue'
step claude 6 start --goal 'Review retry behavior'
read -r _ thread _ packet <<< "$output"
[[ -s queue.log ]]
read_packet codex
message=$'Yes. Reuse the ID so the server can recognize a duplicate.\nSTATE: continue'
step codex 6 reply "$packet" --claim "$claim"
read -r _ packet _ <<< "$output"
read_packet claude
message=$'Agreed. Add a test for a lost response.\nSTATE: done Reuse the request ID on retry'
step claude 6 reply "$packet" --claim "$claim"
read -r _ packet _ <<< "$output"
step codex 6 read "$packet"
step operator 6 status
[[ $output == *"thread $thread closed "* ]]
step operator 8 audit "$thread"
