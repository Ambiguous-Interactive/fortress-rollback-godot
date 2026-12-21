#!/usr/bin/env python3
"""Run scripts/github/iteration_report.py with per-call retries and fewer workers.

This devcontainer's concurrent `gh api` sweeps fail in GitHub-side bursts
(TLS handshake timeouts, unexpected EOFs, minutes-long HTTP 502 streaks)
while the rate limit stays healthy, and whole-process restarts lose all
progress at a random late point. This wrapper runs the measurement script
unmodified and retries only transient subprocess failures with capped
backoff, logging every retry to stderr so transcripts record them.

Usage: python3 scripts/github/iteration_report_retry.py <iteration_report.py args>
"""
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import iteration_report  # noqa: E402

MAX_TRIES = 30
BACKOFF_S = 30
BACKOFF_CAP_S = 240
MAX_WORKERS = 3
TRANSIENT = (
    "TLS handshake timeout",
    "unexpected EOF",
    "connection reset",
    "connection refused",
    "Client.Timeout",
    "error connecting to",
    "bad gateway",
    "Bad Gateway",
    "internal server error",
    "500 Internal Server Error",
    "502",
    "503",
    "rate limit",
    "abuse",
)

original_check_output = subprocess.check_output
original_executor = iteration_report.ThreadPoolExecutor


def patient_executor(*args, **kwargs):
    if kwargs.get("max_workers", 0) and kwargs["max_workers"] > MAX_WORKERS:
        kwargs["max_workers"] = MAX_WORKERS
    return original_executor(*args, **kwargs)


def transient_reason(stderr: str):
    lowered = stderr.lower()
    for needle in TRANSIENT:
        if needle.lower() in lowered:
            return needle
    return None


def retrying_check_output(*args, **kwargs):
    if not kwargs.get("stderr"):
        kwargs["stderr"] = subprocess.PIPE
    last_error = None
    for attempt in range(1, MAX_TRIES + 1):
        try:
            return original_check_output(*args, **kwargs)
        except subprocess.CalledProcessError as error:
            last_error = error
            raw = error.stderr
            stderr = raw.decode(errors="replace") if isinstance(raw, bytes) else str(raw or "")
            reason = transient_reason(stderr)
            if attempt == MAX_TRIES or reason is None:
                sys.stderr.write(stderr)
                raise
            print(
                f"retry {attempt}/{MAX_TRIES - 1} after transient failure ({reason}): "
                f"{stderr.strip()[:120]}",
                file=sys.stderr,
                flush=True,
            )
            time.sleep(min(BACKOFF_S * attempt, BACKOFF_CAP_S))
    raise last_error


subprocess.check_output = retrying_check_output
iteration_report.ThreadPoolExecutor = patient_executor
sys.argv = ["iteration_report.py"] + sys.argv[1:]
iteration_report.main()
