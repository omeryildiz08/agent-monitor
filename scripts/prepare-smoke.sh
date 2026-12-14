#!/bin/bash
set -euo pipefail
umask 077

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--running-app" ) ]]; then
    printf 'Kullanım %s\n' "$0" >&2
    exit 1
fi

scratch="$(mktemp -d /private/tmp/agent-monitor-smoke.XXXXXX)"
repo="$scratch/AgentMonitor-Test"
mkdir -p "$repo" "$scratch/data"
git init -q -b review-test "$repo"
printf 'let total = 42\n' > "$repo/Sample.swift"
git -C "$repo" add -- Sample.swift

/usr/bin/python3 - "$scratch" "$repo" <<'PY'
import json
import sys
from pathlib import Path
from uuid import uuid4

directory, repo = sys.argv[1:]
scratch = Path(directory)

event = {
    "hook_event_name": "Stop",
    "session_id": str(uuid4()),
    "cwd": repo,
    "last_assistant_message": "Örnek Claude yanıtı.",
}
(scratch / "stop.json").write_text(json.dumps(event, ensure_ascii=False) + "\n")
PY

printf '%s\n' "$scratch"
