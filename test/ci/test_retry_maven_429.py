"""Behavioral checks for the Maven Central 429 retry wrapper."""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'tool/ci'))
import retry_maven_429 as retry

RATE_LIMITED = (
    "Could not GET 'https://repo.maven.apache.org/maven2/a/b/1/b-1.pom'. "
    'Received status code 429 from server: Too Many Requests'
)


class Runner:
    def __init__(self, *results):
        self.results = list(results)
        self.calls = 0

    def __call__(self, command):
        self.calls += 1
        return self.results.pop(0)


def invoke(runner):
    sleeps = []
    with redirect_stderr(StringIO()), redirect_stdout(StringIO()):
        code = retry.main(['x', '--', 'gradle', 'test'], runner, sleeps.append)
    return code, sleeps


class RetryMaven429Test(unittest.TestCase):
    def test_transient_429_then_success(self):
        runner = Runner((1, RATE_LIMITED), (0, 'BUILD SUCCESSFUL'))
        code, sleeps = invoke(runner)
        self.assertEqual(code, 0)
        self.assertEqual(runner.calls, 2)
        self.assertEqual(sleeps, [30])

    def test_persistent_429_fails_after_backoff(self):
        runner = Runner(*[(1, RATE_LIMITED)] * 4)
        code, sleeps = invoke(runner)
        self.assertEqual(code, 1)
        self.assertEqual(runner.calls, 4)
        self.assertEqual(sleeps, [30, 60, 120])

    def test_other_failures_are_not_retried(self):
        for output in (
            'compileJava FAILED',
            "Could not GET 'https://example.com/a'. "
            'Received status code 429 from server',
            "Could not GET 'https://repo.maven.apache.org/a'. "
            'Received status code 503 from server',
        ):
            runner = Runner((3, output))
            code, sleeps = invoke(runner)
            self.assertEqual((code, runner.calls, sleeps), (3, 1, []))

    def test_success_with_429_text_is_not_retried(self):
        runner = Runner((0, RATE_LIMITED))
        self.assertEqual(invoke(runner), (0, []))
        self.assertEqual(runner.calls, 1)

    def test_runs_real_command(self):
        with redirect_stdout(StringIO()) as out:
            code = retry.main(['x', '--', sys.executable, '-c', 'print("hi")'])
        self.assertEqual(code, 0)
        self.assertEqual(out.getvalue(), 'hi\n')

    def test_requires_command(self):
        with redirect_stderr(StringIO()):
            self.assertEqual(retry.main(['x']), 2)


if __name__ == '__main__':
    unittest.main()
