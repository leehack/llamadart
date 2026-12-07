#!/usr/bin/env python3
"""Run a command, retrying only when Maven Central rate-limits it with HTTP 429.

The matching rule and backoff mirror tool/testing/validation/process.dart and
bundle.dart. Output is streamed as it arrives, so a persistent 429 or any other
failure exits with the command's own output and exit code.
"""
import re
import subprocess
import sys
import time

BACKOFF_SECONDS = (30, 60, 120)
_MAVEN_RATE_LIMIT = re.compile(
    r"Could not (?:GET|HEAD) '[^']*(?:repo\.maven\.apache\.org|repo1\.maven\.org)[^']*'"
    r'\.\s*Received status code 429 from server'
)


def is_maven_rate_limit(returncode, output):
    return returncode != 0 and _MAVEN_RATE_LIMIT.search(output) is not None


def _run(command):
    process = subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors='replace',
    )
    lines = []
    for line in process.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    return process.wait(), ''.join(lines)


def main(argv, run=_run, sleep=time.sleep):
    command = argv[1:]
    if command[:1] == ['--']:
        command = command[1:]
    if not command:
        print('usage: retry_maven_429.py -- <command> [args...]', file=sys.stderr)
        return 2
    returncode, output = run(command)
    for attempt, delay in enumerate(BACKOFF_SECONDS, start=1):
        if not is_maven_rate_limit(returncode, output):
            break
        print(
            f'Maven Central returned HTTP 429; retrying in {delay}s '
            f'({attempt}/{len(BACKOFF_SECONDS)}).',
            file=sys.stderr,
        )
        sleep(delay)
        returncode, output = run(command)
    return returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv))
