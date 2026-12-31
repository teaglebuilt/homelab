"""Send the feed-agent one triage request over A2A and wait for its receipt.

The window is computed here, not by the model: the agent cannot tell time, and
a fixed `since` makes each run's input reproducible from the logs.
"""

from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timedelta, timezone

ENDPOINT = os.environ["A2A_ENDPOINT"]  # .../agents/<namespace>/<agent>
WINDOW_HOURS = float(os.environ.get("TRIAGE_WINDOW_HOURS", "3"))
LIMIT = int(os.environ.get("TRIAGE_LIMIT", "40"))
EXCLUDE = [c for c in json.loads(os.environ.get("TRIAGE_EXCLUDE_CATEGORIES", "[]")) if c]
TIMEOUT = float(os.environ.get("TRIAGE_TIMEOUT_SECONDS", "900"))
POLL = 10
BUSY_RETRY = 300
TERMINAL = {
    "TASK_STATE_COMPLETED", "TASK_STATE_FAILED", "TASK_STATE_CANCELED",
    "TASK_STATE_REJECTED", "TASK_STATE_INPUT_REQUIRED", "TASK_STATE_AUTH_REQUIRED",
}


def rpc(method: str, params: dict) -> dict:
    body = json.dumps(
        {"jsonrpc": "2.0", "id": str(uuid.uuid4()), "method": method, "params": params}
    ).encode()
    req = urllib.request.Request(
        ENDPOINT, data=body, method="POST",
        headers={"content-type": "application/json", "A2A-Version": "1.0",
                 "X-User-Id": "feed-triage"},
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read())


def request_text() -> str:
    since = datetime.now(timezone.utc) - timedelta(hours=WINDOW_HOURS)
    return json.dumps({
        "task": "triage",
        "since": since.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "limit": LIMIT,
        "exclude_categories": EXCLUDE,
    })


def send(text: str) -> dict:
    """SendMessage, retrying while the agent is still busy with an earlier task."""
    deadline = time.monotonic() + BUSY_RETRY
    while True:
        resp = rpc("SendMessage", {
            "configuration": {"returnImmediately": True},
            "message": {"messageId": str(uuid.uuid4()), "role": "ROLE_USER",
                        "parts": [{"text": text}]},
        })
        reasons = [d.get("metadata", {}).get("reason") for d in resp.get("error", {}).get("data", [])]
        if "KAGENT_SEND_NOT_ACCEPTED" in reasons and time.monotonic() < deadline:
            print("agent busy with an earlier task; retrying in 10s", file=sys.stderr)
            time.sleep(10)
            continue
        if "error" in resp:
            raise RuntimeError(f"A2A error: {json.dumps(resp['error'])}")
        result = resp["result"]
        return result.get("task", result)


def wait(task: dict) -> dict:
    deadline = time.monotonic() + TIMEOUT
    while task.get("status", {}).get("state") not in TERMINAL:
        if time.monotonic() > deadline:
            rpc("CancelTask", {"id": task["id"]})
            raise TimeoutError(f"task {task['id']} still {task['status']['state']} after {TIMEOUT}s")
        time.sleep(POLL)
        try:
            task = rpc("GetTask", {"id": task["id"]}).get("result", task)
        except (urllib.error.URLError, TimeoutError) as exc:
            # A failed poll is retried on the next tick; the deadline bounds it.
            print(f"poll failed: {exc}", file=sys.stderr)
    return task


def final_text(task: dict) -> str:
    parts = [p for a in task.get("artifacts", []) for p in a.get("parts", [])]
    if not parts:
        parts = task.get("status", {}).get("message", {}).get("parts", [])
    return "\n".join(p["text"] for p in parts if "text" in p)


def main() -> int:
    text = request_text()
    print(f"request: {text}", file=sys.stderr)
    task = wait(send(text))
    state = task["status"]["state"]
    print(json.dumps({"task_id": task.get("id"), "context_id": task.get("contextId"),
                      "state": state}), file=sys.stderr)
    print(final_text(task))
    return 0 if state == "TASK_STATE_COMPLETED" else 1


if __name__ == "__main__":
    sys.exit(main())
