"""Offline tests for preview discovery and guarded Space deletion."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'tool/ci'))
import preview_sweep as sweep


class PreviewSweepTest(unittest.TestCase):
    @staticmethod
    def response(status, *, number=7, state='closed', merged=False):
        body = json.dumps({'number': number, 'state': state, 'merged': merged}).encode()
        return subprocess.CompletedProcess(
            args=['gh'], returncode=0 if status == 200 else 1,
            stdout=f'HTTP/2.0 {status} Reason\r\nHeader: value\r\n\r\n'.encode() + body,
            stderr=b'private token and signed URL')

    @staticmethod
    def http_error(status):
        error = RuntimeError('private token and signed URL')
        error.response = SimpleNamespace(status_code=status)
        return error

    @staticmethod
    def spaces(numbers):
        api = Mock()
        api.list_spaces.return_value = [
            SimpleNamespace(id=f'leehack/llamadart-chat-pr-{number}')
            for number in numbers
        ]
        return api

    @staticmethod
    def graphql_response(states, *, errors=None):
        body = {'data': {'repository': {
            f'pr{number}': {'number': number, 'state': state} if state else None
            for number, state in states.items()
        }}}
        if errors:
            body['errors'] = errors
        return subprocess.CompletedProcess(
            args=['gh'], returncode=1 if errors else 0,
            stdout=json.dumps(body).encode(), stderr=b'private token and signed URL')

    def batch_numbers(self, args):
        self.assertEqual(args[:4], ['gh', 'api', 'graphql', '-f'])
        return [int(number) for number in re.findall(r'pullRequest\(number:\s*([0-9]+)\)', args[4])]

    def test_open_backlog_does_not_hide_closed_previews(self):
        api = self.spaces(range(1, 261))

        def respond(args, **kwargs):
            return self.graphql_response({
                number: 'OPEN' if number <= 256 else 'CLOSED'
                for number in self.batch_numbers(args)
            })

        with patch.object(sweep.subprocess, 'run', side_effect=respond) as run:
            self.assertEqual(sweep.list_closed_previews(api), ['257', '258', '259', '260'])
        self.assertEqual(run.call_count, 3)
        self.assertEqual([len(self.batch_numbers(item.args[0])) for item in run.call_args_list],
                         [100, 100, 60])

    def test_failed_batches_and_unresolved_entries_stay_out_of_matrix(self):
        api = self.spaces(range(1, 302))
        responses = [
            self.graphql_response({1: 'CLOSED'}, errors=[{
                'type': 'FORBIDDEN', 'message': 'private token and signed URL',
            }]),
            subprocess.TimeoutExpired('private token and signed URL', 30),
            self.graphql_response({
                201: None, 202: 'OPEN', 203: 'UNKNOWN', 300: 'MERGED',
            }, errors=[{
                'type': 'NOT_FOUND', 'path': ['repository', 'pr201'],
                'message': 'private token and signed URL',
            }]),
            self.graphql_response({999: 'CLOSED'}),
        ]
        stderr = io.StringIO()
        with patch.object(sweep.subprocess, 'run', side_effect=responses), redirect_stderr(stderr):
            self.assertEqual(sweep.list_closed_previews(api), ['300'])
        self.assertIn('::warning::read_pr_batch', stderr.getvalue())
        self.assertIn('unresolved', stderr.getvalue())
        self.assertNotIn('private token and signed URL', stderr.getvalue())
        api.delete_repo.assert_not_called()

    def test_request_cap_scans_oldest_candidates_then_restarts_next_sweep(self):
        candidates = list(range(1003, 0, -1))
        api = self.spaces(candidates)

        def respond(args, **kwargs):
            return self.graphql_response({
                number: 'CLOSED' if number in (1, 2, 3, 1001, 1002, 1003) else 'OPEN'
                for number in self.batch_numbers(args)
            })

        stderr = io.StringIO()
        with patch.object(sweep.subprocess, 'run', side_effect=respond) as run, redirect_stderr(stderr):
            self.assertEqual(sweep.list_closed_previews(api), ['1', '2', '3'])
            self.assertEqual(run.call_count, 10)
            self.assertEqual(self.batch_numbers(run.call_args.args[0]), list(range(901, 1001)))
            self.assertIn('10-request limit', stderr.getvalue())
            self.assertIn('3 candidates unqueried', stderr.getvalue())
            self.assertEqual(sweep.list_closed_previews(self.spaces(candidates[:-3])),
                             ['1001', '1002', '1003'])
            self.assertEqual(run.call_count, 20)

    def test_only_exact_ids_for_closed_prs_are_listed(self):
        api = Mock()
        api.list_spaces.return_value = iter(SimpleNamespace(id=space) for space in [
            'leehack/llamadart', 'leehack/llamadart-chat-pr-0',
            'leehack/llamadart-chat-pr-01', 'leehack/llamadart-chat-pr-7-extra',
            'leehack/llamadart-chat-pr-7\n', 'other/llamadart-chat-pr-7',
            'leehack/llamadart-chat-pr-7', 'leehack/llamadart-chat-pr-8',
            'leehack/llamadart-chat-pr-9', 'leehack/llamadart-chat-pr-10',
            'leehack/llamadart-chat-pr-7', 'leehack/llamadart-chat-pr-2147483648',
        ])
        response = self.graphql_response({7: 'CLOSED', 8: 'OPEN', 9: None, 10: 'MERGED'})
        with patch.object(sweep.subprocess, 'run', return_value=response) as run, redirect_stderr(io.StringIO()):
            self.assertEqual(sweep.list_closed_previews(api), ['7', '10'])
        api.list_spaces.assert_called_once_with(author='leehack')
        run.assert_called_once()
        self.assertEqual(self.batch_numbers(run.call_args.args[0]), [7, 8, 9, 10])
        self.assertEqual(run.call_args.kwargs, {'capture_output': True, 'timeout': 30})
        api.delete_repo.assert_not_called()

    def test_matrix_is_capped_at_the_oldest_256_closed_prs(self):
        api = self.spaces(range(260, 0, -1))

        def respond(args, **kwargs):
            return self.graphql_response({number: 'CLOSED' for number in self.batch_numbers(args)})

        with patch.object(sweep.subprocess, 'run', side_effect=respond):
            self.assertEqual(sweep.list_closed_previews(api),
                             [str(number) for number in range(1, 257)])
        api.delete_repo.assert_not_called()

    def test_empty_matrix_is_written_to_workflow_output(self):
        api = Mock()
        api.list_spaces.return_value = []
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / 'output'
            with patch.dict(os.environ, {
                    'GITHUB_REPOSITORY': 'leehack/llamadart',
                    'GITHUB_REF': 'refs/heads/main', 'GITHUB_EVENT_NAME': 'schedule',
                    'GITHUB_OUTPUT': str(output), 'HF_TOKEN': 'secret-token'}), patch.dict(
                    sys.modules, huggingface_hub=SimpleNamespace(HfApi=Mock(return_value=api))):
                sweep.main(['list'])
            self.assertEqual(output.read_text(), 'prs=[]\n')

    def test_only_trusted_main_dispatch_or_schedule_can_run(self):
        env = {'GITHUB_REPOSITORY': 'leehack/llamadart', 'GITHUB_REF': 'refs/heads/main',
               'GITHUB_EVENT_NAME': 'workflow_dispatch', 'HF_TOKEN': 'secret-token'}
        client = Mock()
        for key, value in [('GITHUB_REPOSITORY', 'other/llamadart'),
                           ('GITHUB_REF', 'refs/heads/topic'),
                           ('GITHUB_EVENT_NAME', 'pull_request')]:
            for action in ('list', 'delete'):
                with self.subTest(key=key, action=action), patch.dict(
                        os.environ, {**env, key: value}), patch.dict(
                        sys.modules, huggingface_hub=SimpleNamespace(HfApi=client)):
                    with self.assertRaises(SystemExit):
                        sweep.main([action])
        client.assert_not_called()

    def test_delete_validates_the_pr_number_before_any_api_call(self):
        api = Mock()
        with patch.object(sweep.subprocess, 'run') as read:
            for number in ('0', '01', '7-extra', '7\n', 'leehack/llamadart', ''):
                with self.subTest(number=number), self.assertRaises(ValueError):
                    sweep.delete_closed_preview(api, number)
        read.assert_not_called()
        api.delete_repo.assert_not_called()

    def test_reopen_after_listing_skips_the_delete(self):
        api = Mock()
        api.list_spaces.return_value = [SimpleNamespace(id='leehack/llamadart-chat-pr-7')]
        responses = [self.graphql_response({7: 'CLOSED'}), self.response(200, state='open')]
        with patch.object(sweep.subprocess, 'run', side_effect=responses) as read:
            [number] = sweep.list_closed_previews(api)
            sweep.delete_closed_preview(api, number)
        api.delete_repo.assert_not_called()
        self.assertEqual(read.call_count, 2)

    def test_missing_pr_at_delete_time_skips_the_delete(self):
        api = Mock()
        with patch.object(sweep.subprocess, 'run', return_value=self.response(404)):
            sweep.delete_closed_preview(api, '7')
        api.delete_repo.assert_not_called()

    def test_delete_uses_exact_id_and_missing_space_is_success(self):
        for error in (None, self.http_error(404)):
            with self.subTest(error=type(error).__name__):
                api = Mock()
                api.delete_repo.side_effect = error
                with patch.object(sweep.subprocess, 'run', return_value=self.response(200)):
                    sweep.delete_closed_preview(api, '7')
                api.delete_repo.assert_called_once_with(
                    repo_id='leehack/llamadart-chat-pr-7', repo_type='space')

    def test_failures_exit_with_only_safe_diagnostics(self):
        env = {'GITHUB_REPOSITORY': 'leehack/llamadart', 'GITHUB_REF': 'refs/heads/main',
               'GITHUB_EVENT_NAME': 'workflow_dispatch', 'HF_TOKEN': 'secret-token',
               'PREVIEW_PR_NUMBER': '7'}

        def broken_listing():
            yield SimpleNamespace(id='leehack/llamadart-chat-pr-7')
            raise self.http_error(429)

        for action, response, expected in [
            ('list', self.response(200), 'list_spaces leehack HTTP 429 RuntimeError'),
            ('delete', self.response(403),
             'read_pr leehack/llamadart-chat-pr-7 HTTP 403 CalledProcessError'),
            ('delete', self.response(200),
             'delete_repo leehack/llamadart-chat-pr-7 HTTP 500 RuntimeError'),
        ]:
            api = Mock()
            api.list_spaces.return_value = broken_listing()
            api.delete_repo.side_effect = self.http_error(500)
            stdout = io.StringIO()
            with (
                self.subTest(expected=expected),
                patch.dict(os.environ, env),
                patch.dict(sys.modules, huggingface_hub=SimpleNamespace(HfApi=Mock(return_value=api))),
                patch.object(sweep.subprocess, 'run', return_value=response),
                redirect_stdout(stdout),
                self.assertRaises(SystemExit) as caught,
            ):
                sweep.main([action])
            self.assertEqual(str(caught.exception), expected)
            self.assertEqual(stdout.getvalue(), '')
            if response.returncode:
                api.delete_repo.assert_not_called()
