import importlib.util
import os
from pathlib import Path
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location(
    'rerun_unacquired_jobs', ROOT / 'tool/ci/rerun_unacquired_jobs.py',
)
rerun = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rerun)

PR_RUN = 47073124809
MAIN_MACOS_RUN = 47121629281
BUNDLE_RUN_ID = 47305830451
BUNDLE_WORKFLOW = 'validation_bundles.yml'
PR_HEAD = '97d487df974bcbaa1e0a83d72226c109de3462a8'
PR_AGGREGATE = 'Test Linux & Web (with Coverage)'
MAC_AGGREGATE = 'Main macOS result'
ACQUISITION = 'The job was not acquired by Runner of type hosted even after multiple attempts'


def run(run_id=PR_RUN, workflow='ci.yml', event='pull_request', **fields):
    return {
        'id': run_id, 'path': f'.github/workflows/{workflow}', 'event': event,
        'run_attempt': 1, 'status': 'completed', 'conclusion': 'failure',
        'head_sha': PR_HEAD, 'head_branch': 'fix/studio-npu-preset-thinking',
        'pull_requests': [{'number': 2619}],
        **fields,
    }


def job(job_id, name, conclusion='cancelled', steps=0, runner_id=0, runner_name=''):
    return {
        'id': job_id, 'name': name, 'status': 'completed', 'conclusion': conclusion,
        'steps': [{}] * steps, 'runner_id': runner_id, 'runner_name': runner_name,
    }


def aggregate(job_id, name):
    return job(job_id, name, 'failure', steps=5, runner_id=1000175392, runner_name='hosted')


PR_STARVED = job(144137776150, 'Studio macOS lifecycle and accessibility')
PR_JOBS = [PR_STARVED, aggregate(144146323887, PR_AGGREGATE)]
PR_ANNOTATIONS = {PR_STARVED['id']: [ACQUISITION]}
PR_OPEN = {'state': 'open', 'head': {'sha': PR_HEAD}}

MAC_RUN = run(
    MAIN_MACOS_RUN, 'main_macos.yml', 'push', head_branch='main', pull_requests=[],
    head_sha='6669d4fb09805e848bb3d7c497472329266af4a0',
)
MAC_STARVED = [
    job(144313283448, 'Main macOS Test Native (macos, 2/2)'),
    job(144313283489, 'Main macOS Test Native (macos, 1/2)'),
    job(144313283523, 'Main macOS Companion Packages'),
]
MAC_JOBS = [*MAC_STARVED, aggregate(144323433876, MAC_AGGREGATE)]
MAC_ANNOTATIONS = {entry['id']: [ACQUISITION] for entry in MAC_STARVED}

BUNDLE_RUN = run(
    BUNDLE_RUN_ID, BUNDLE_WORKFLOW, 'push', head_branch='release/0.25.x',
    head_sha='2342b9553a1ad1da00ae7ab1fbdb217f33000b93', pull_requests=[],
)
BUNDLE_STARVED = job(144948607809, 'Desktop macos-15')
BUNDLE_ANDROID = job(144948607701, 'App android', 'success')
BUNDLE_JOBS = [
    job(144948459920, 'Select affected bundle targets', 'success'),
    BUNDLE_ANDROID,
    job(144948607758, 'Desktop windows-2022', 'success'),
    job(144948607796, 'App web', 'success'),
    BUNDLE_STARVED,
    job(144948607852, 'Desktop ubuntu-24.04', 'success'),
    job(144948607861, 'App ios-inputs', 'success'),
    aggregate(144956792362, 'Validation bundle result'),
]


class ValidationBundleApiTest(unittest.TestCase):
    def setUp(self):
        self.run_path = f'/actions/runs/{BUNDLE_RUN_ID}'
        self.jobs_path = f'{self.run_path}/attempts/1/jobs?per_page=100&page=1'
        self.annotations_path = (
            f"/check-runs/{BUNDLE_STARVED['id']}/annotations?per_page=100&page=1"
        )
        self.responses = {
            self.run_path: BUNDLE_RUN,
            self.jobs_path: {'total_count': len(BUNDLE_JOBS), 'jobs': BUNDLE_JOBS},
            self.annotations_path: [{'message': ACQUISITION}],
        }
        self.api = Mock(side_effect=lambda path: self.responses[path])
        self.post = Mock()

    def evaluate(self, *, dry_run=False):
        return rerun.evaluate(self.api, self.post, BUNDLE_RUN_ID, 1, dry_run=dry_run)

    def use_pr_run(self):
        self.responses[self.run_path] = run(BUNDLE_RUN_ID, BUNDLE_WORKFLOW)
        self.responses['/pulls/2619'] = PR_OPEN
        self.newest_path = (
            f'/actions/workflows/{BUNDLE_WORKFLOW}/runs?head_sha={PR_HEAD}'
            '&event=pull_request&per_page=1'
        )
        self.responses[self.newest_path] = {'workflow_runs': [{'id': BUNDLE_RUN_ID}]}

    def test_historical_release_starvation_retries_only_failed_jobs(self):
        self.assertEqual(self.evaluate(dry_run=True), 'RERUN')
        self.post.assert_not_called()
        self.assertEqual(self.evaluate(), 'RERUN')
        self.post.assert_called_once_with(f'{self.run_path}/rerun-failed-jobs')

    def test_main_push_can_retry(self):
        self.responses[self.run_path] = {**BUNDLE_RUN, 'head_branch': 'main'}
        self.assertEqual(self.evaluate(), 'RERUN')
        self.post.assert_called_once_with(f'{self.run_path}/rerun-failed-jobs')

    def test_dispatch_and_schedule_are_ineligible(self):
        for event in ('workflow_dispatch', 'schedule'):
            with self.subTest(event=event):
                self.responses[self.run_path] = {**BUNDLE_RUN, 'event': event}
                self.assertEqual(self.evaluate(), 'SKIP: workflow or event is ineligible')
        self.post.assert_not_called()

    def test_pushes_outside_main_and_patch_branches_are_ineligible(self):
        branches = ('topic', 'release/0.25', 'release/0.25.1', 'release/0.25.x/topic', None)
        for branch in branches:
            with self.subTest(branch=branch):
                self.responses[self.run_path] = {**BUNDLE_RUN, 'head_branch': branch}
                self.assertEqual(
                    self.evaluate(),
                    'SKIP: Validation bundles push is outside main or a patch release branch',
                )
        self.post.assert_not_called()

    def test_real_desktop_or_mixed_android_failure_blocks_rerun(self):
        for failing_job in (BUNDLE_STARVED, BUNDLE_ANDROID):
            with self.subTest(job=failing_job['name']):
                failure = {
                    **failing_job, 'conclusion': 'failure', 'steps': [{}],
                    'runner_id': 1000178386, 'runner_name': 'hosted',
                }
                jobs = [failure if entry == failing_job else entry for entry in BUNDLE_JOBS]
                self.responses[self.jobs_path] = {'total_count': len(jobs), 'jobs': jobs}
                self.assertEqual(self.evaluate(), 'SKIP: unrelated unsuccessful job')
        self.post.assert_not_called()

    def test_cancelled_bundle_job_requires_acquisition_annotation(self):
        self.responses[self.annotations_path] = [{'message': 'Cancelled by concurrency'}]
        self.assertEqual(self.evaluate(), 'SKIP: unrelated unsuccessful job')
        self.post.assert_not_called()

    def test_acquisition_annotation_cannot_override_steps_or_runner(self):
        for fields in ({'steps': [{}]}, {'runner_id': 1000178386}):
            with self.subTest(fields=fields):
                changed = {**BUNDLE_STARVED, **fields}
                jobs = [changed if entry == BUNDLE_STARVED else entry for entry in BUNDLE_JOBS]
                self.responses[self.jobs_path] = {'total_count': len(jobs), 'jobs': jobs}
                self.assertEqual(self.evaluate(), 'SKIP: unrelated unsuccessful job')
        self.post.assert_not_called()

    def test_current_open_pr_can_retry(self):
        self.use_pr_run()
        self.assertEqual(self.evaluate(), 'RERUN')
        self.post.assert_called_once_with(f'{self.run_path}/rerun-failed-jobs')

    def test_pr_eligibility_is_checked_before_and_after_initial_decision(self):
        self.use_pr_run()
        wrong_head = {**PR_OPEN, 'head': {'sha': 'b' * 40}}
        newer_run = {'workflow_runs': [{'id': BUNDLE_RUN_ID + 1}]}
        cases = (
            ('/pulls/2619', {**PR_OPEN, 'state': 'closed'}, 'PR is not open on the run head'),
            ('/pulls/2619', wrong_head, 'PR is not open on the run head'),
            (self.newest_path, newer_run, 'Validation bundles run is superseded'),
        )
        for path, ineligible, reason in cases:
            for recheck in (False, True):
                with self.subTest(reason=reason, recheck=recheck, response=ineligible):
                    responses = iter([self.responses[path], ineligible] if recheck else [ineligible])
                    def get(key):
                        return next(responses) if key == path else self.responses[key]

                    self.api.side_effect = get
                    self.assertEqual(self.evaluate(), f'SKIP: {reason}')
        self.post.assert_not_called()


class DecisionTest(unittest.TestCase):
    def pr_decision(self, candidate=None, jobs=None, annotations=None, **context):
        return rerun.skip_reason(
            run() if candidate is None else candidate,
            PR_JOBS if jobs is None else jobs,
            PR_ANNOTATIONS if annotations is None else annotations,
            **{'pull_request': PR_OPEN, 'newest_run_id': PR_RUN, **context},
        )

    def test_historical_pr_starvation_is_eligible(self):
        # The jobs and annotation are from attempt 1. The PR/open and newest
        # state is supplied offline because PR #2619 has since merged.
        jobs = [
            *PR_JOBS,
            job(144137356726, 'Select affected checks', 'success', steps=8,
                runner_id=1000175382, runner_name='GitHub Actions 1000175382'),
            job(144137359111, 'Default native consumer qualification (manual)', 'skipped',
                runner_id=None, runner_name=None),
        ]
        self.assertIsNone(self.pr_decision(jobs=jobs))

    def test_historical_main_macos_starvation_is_eligible(self):
        self.assertIsNone(rerun.skip_reason(
            MAC_RUN, MAC_JOBS, MAC_ANNOTATIONS, newest_run_id=MAIN_MACOS_RUN,
        ))

    def test_mixed_chrome_failure_blocks_rerun(self):
        starved = job(144322461591, 'Test Native (macos, 1/2)')
        jobs = [
            starved,
            job(144322461235, 'Test Web (Chrome, 2/3)', 'failure', steps=11,
                runner_id=1000175940, runner_name='hosted'),
            aggregate(144340905164, PR_AGGREGATE),
        ]
        candidate = run(
            47125847334, head_sha='8b9754d5e7eb17083b473557aa747b8293f0292e',
            pull_requests=[{'number': 2635}],
        )
        self.assertEqual(self.pr_decision(
            candidate, jobs, {starved['id']: [ACQUISITION]},
            pull_request={'state': 'open', 'head': {'sha': candidate['head_sha']}},
            newest_run_id=candidate['id'],
        ), 'unrelated unsuccessful job')

    def test_linux_timeout_blocks_rerun(self):
        timeout = job(144332104650, 'Test Linux VM (3/3)', steps=21,
                      runner_id=1000175968, runner_name='hosted')
        jobs = [timeout, aggregate(144353434850, PR_AGGREGATE)]
        candidate = run(
            47128554391, event='push', head_branch='main', conclusion='cancelled',
            head_sha='4ce2e545013cd364d490d3a478925d58cf3534c1', pull_requests=[],
        )
        self.assertEqual(rerun.skip_reason(candidate, jobs, {}), 'run is not a completed failure')
        self.assertEqual(
            rerun.skip_reason({**candidate, 'conclusion': 'failure'}, jobs, {}),
            'unrelated unsuccessful job',
        )

    def test_cancelled_without_acquisition_annotation_blocks_rerun(self):
        pending = job(143527159195, 'Studio packages')
        jobs = [pending, aggregate(143533380763, PR_AGGREGATE)]
        candidate = run(
            46899992031, conclusion='cancelled', head_branch='feat/linux-openvino-npu',
            head_sha='60a8c9c4286e0b49228180aaa4e54fd6ca62fce7', pull_requests=[],
        )
        self.assertEqual(self.pr_decision(candidate, jobs), 'run is not a completed failure')
        self.assertEqual(self.pr_decision(
            {**candidate, 'conclusion': 'failure'}, jobs,
            {pending['id']: ['Canceling since a higher priority waiting request for CI-2587 exists']},
            pull_request={'state': 'open', 'head': {'sha': candidate['head_sha']}},
            newest_run_id=candidate['id'],
        ), 'unrelated unsuccessful job')

    def test_genuine_failure_blocks_rerun(self):
        candidate = run(
            46901812184, head_branch='feat/linux-openvino-npu',
            head_sha='221f8ceeb2a9959386c038921508b2ee94e40a5d', pull_requests=[],
        )
        jobs = [
            job(143537155780, 'Test Linux VM (1/3)', 'failure', steps=21,
                runner_id=1000174004, runner_name='hosted'),
            aggregate(143549262164, PR_AGGREGATE),
        ]
        self.assertEqual(rerun.skip_reason(candidate, jobs, {}), 'unrelated unsuccessful job')

    def test_annotation_does_not_override_steps_or_runner(self):
        for fields in ({'steps': [{}]}, {'runner_id': 42}, {'runner_name': 'hosted'}):
            with self.subTest(fields=fields):
                self.assertEqual(
                    self.pr_decision(jobs=[{**PR_STARVED, **fields}, PR_JOBS[1]]),
                    'unrelated unsuccessful job',
                )

    def test_aggregate_failure_alone_cannot_trigger_rerun(self):
        self.assertEqual(self.pr_decision(jobs=PR_JOBS[1:]), 'no unacquired job')

    def test_job_snapshot_must_be_complete(self):
        jobs = [{**PR_STARVED, 'status': 'in_progress'}, PR_JOBS[1]]
        self.assertEqual(self.pr_decision(jobs=jobs), 'job snapshot is incomplete')

    def test_only_a_failed_aggregate_is_rerun_eligible(self):
        for conclusion in ('cancelled', 'timed_out'):
            with self.subTest(conclusion=conclusion):
                jobs = [PR_STARVED, {**PR_JOBS[1], 'conclusion': conclusion}]
                self.assertEqual(self.pr_decision(jobs=jobs), 'unrelated unsuccessful job')

    def test_attempt_four_is_the_cap(self):
        self.assertIsNone(self.pr_decision(run(run_attempt=3)))
        self.assertEqual(self.pr_decision(run(run_attempt=4)), 'attempt outside retry budget')

    def test_manual_qualification_run_is_excluded(self):
        self.assertEqual(
            self.pr_decision(run(event='workflow_dispatch')), 'workflow or event is ineligible',
        )

    def test_pr_must_be_open_on_the_run_head(self):
        self.assertEqual(
            self.pr_decision(pull_request={**PR_OPEN, 'state': 'closed'}),
            'PR is not open on the run head',
        )
        self.assertEqual(
            self.pr_decision(pull_request={**PR_OPEN, 'head': {'sha': 'b' * 40}}),
            'PR is not open on the run head',
        )

    def test_pr_run_must_be_newest_for_head(self):
        self.assertEqual(self.pr_decision(newest_run_id=PR_RUN + 1), 'CI run is superseded')

    def test_main_macos_run_must_be_newest_on_main(self):
        self.assertEqual(rerun.skip_reason(
            MAC_RUN, MAC_JOBS, MAC_ANNOTATIONS, newest_run_id=47128554549,
        ), 'Main macOS run is superseded')

    def test_main_macos_run_must_have_main_head_branch(self):
        self.assertEqual(rerun.skip_reason(
            {**MAC_RUN, 'head_branch': 'topic'}, MAC_JOBS, MAC_ANNOTATIONS,
            newest_run_id=MAIN_MACOS_RUN,
        ), 'Main macOS run is outside main')


class ApiTest(unittest.TestCase):
    def setUp(self):
        self.run_path = f'/actions/runs/{PR_RUN}'
        self.jobs_path = f'{self.run_path}/attempts/1/jobs?per_page=100&page=1'
        self.annotations_path = f"/check-runs/{PR_STARVED['id']}/annotations?per_page=100&page=1"
        self.newest_path = (
            '/actions/workflows/ci.yml/runs?head_sha=' + PR_HEAD
            + '&event=pull_request&per_page=1'
        )
        self.responses = {
            self.run_path: run(),
            self.jobs_path: {'total_count': len(PR_JOBS), 'jobs': PR_JOBS},
            self.annotations_path: [{'message': ACQUISITION}],
            '/pulls/2619': PR_OPEN,
            self.newest_path: {'workflow_runs': [{'id': PR_RUN}]},
        }
        self.api = Mock(side_effect=lambda path: self.responses[path])
        self.post = Mock()

    def test_dry_run_uses_same_decision_without_post(self):
        self.assertEqual(rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=True), 'RERUN')
        self.post.assert_not_called()

    def test_historical_main_macos_dry_run_requires_newest_main_run(self):
        path = f'/actions/runs/{MAIN_MACOS_RUN}'
        newest = '/actions/workflows/main_macos.yml/runs?branch=main&per_page=1'
        self.responses.update({
            path: MAC_RUN,
            f'{path}/attempts/1/jobs?per_page=100&page=1': {
                'total_count': len(MAC_JOBS), 'jobs': MAC_JOBS,
            },
            newest: {'workflow_runs': [{'id': MAIN_MACOS_RUN}]},
            **{
                f'/check-runs/{job_id}/annotations?per_page=100&page=1': [
                    {'message': message} for message in messages
                ]
                for job_id, messages in MAC_ANNOTATIONS.items()
            },
        })
        self.assertEqual(
            rerun.evaluate(self.api, self.post, MAIN_MACOS_RUN, 1, dry_run=True), 'RERUN',
        )
        self.responses[newest] = {'workflow_runs': [{'id': 47128554549}]}
        self.assertEqual(
            rerun.evaluate(self.api, self.post, MAIN_MACOS_RUN, 1, dry_run=True),
            'SKIP: Main macOS run is superseded',
        )
        self.post.assert_not_called()

    def test_eligible_live_event_posts_only_failed_jobs_endpoint(self):
        self.assertEqual(rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False), 'RERUN')
        self.post.assert_called_once_with(f'{self.run_path}/rerun-failed-jobs')

    def test_old_event_cannot_rerun_newer_attempt(self):
        self.responses[self.run_path] = run(run_attempt=2)
        self.assertIn('SKIP', rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False))
        self.api.assert_called_once_with(self.run_path)
        self.post.assert_not_called()

    def test_attempt_advanced_during_evaluation_cannot_post(self):
        original = self.api.side_effect
        runs = iter([run(), run(run_attempt=2)])
        self.api.side_effect = lambda path: next(runs) if path == self.run_path else original(path)
        self.assertIn('SKIP', rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False))
        self.post.assert_not_called()

    def test_pr_head_changed_during_newest_run_recheck_cannot_post(self):
        rechecking = iter([False, True])

        def get(path):
            if path == self.newest_path and next(rechecking):
                self.responses['/pulls/2619'] = {**PR_OPEN, 'head': {'sha': 'b' * 40}}
            return self.responses[path]

        self.api.side_effect = get
        self.assertEqual(
            rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False),
            'SKIP: PR is not open on the run head',
        )
        self.post.assert_not_called()

    def test_newer_ci_run_for_same_pr_head_cannot_post(self):
        original = self.api.side_effect
        runs = iter([PR_RUN, PR_RUN + 1])

        def get(path):
            if path == self.newest_path:
                return {'workflow_runs': [{'id': next(runs)}]}
            return original(path)

        self.api.side_effect = get
        self.assertEqual(
            rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False),
            'SKIP: CI run is superseded',
        )
        self.post.assert_not_called()

    def test_current_pr_can_be_resolved_from_a_fork_head(self):
        candidate = run(
            pull_requests=[], head_branch='topic',
            head_repository={'id': 123, 'owner': {'login': 'contributor'}},
        )
        self.responses[self.run_path] = candidate
        lookup = '/pulls?state=open&head=contributor%3Atopic&per_page=2'
        self.responses[lookup] = [{'number': 2619, 'head': {'repo': {'id': 123}}}]
        self.assertEqual(rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=True), 'RERUN')
        self.responses[lookup].append({'number': 2620, 'head': {'repo': {'id': 123}}})
        self.assertIn('SKIP', rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=True))
        self.post.assert_not_called()

    def test_fork_head_must_match_repository(self):
        self.responses[self.run_path] = run(
            pull_requests=[], head_branch='topic',
            head_repository={'id': 123, 'owner': {'login': 'contributor'}},
        )
        lookup = '/pulls?state=open&head=contributor%3Atopic&per_page=2'
        self.responses[lookup] = [{'number': 2619, 'head': {'repo': {'id': 456}}}]
        self.assertEqual(
            rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False),
            'SKIP: PR is not open on the run head',
        )
        self.post.assert_not_called()

    def test_superseded_live_pr_fixture_skips(self):
        self.responses[self.run_path] = run(run_attempt=5, conclusion='success', pull_requests=[])
        self.assertIn('SKIP', rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=True))
        self.post.assert_not_called()

    def test_api_failure_cannot_post(self):
        self.api.side_effect = OSError('unavailable')
        with self.assertRaises(OSError):
            rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False)
        self.post.assert_not_called()

    def test_later_job_page_can_veto(self):
        passed = [job(index, 'success', 'success') for index in range(1, 99)]
        self.responses[self.jobs_path] = {'total_count': 101, 'jobs': [*PR_JOBS, *passed]}
        self.responses[self.jobs_path.removesuffix('1') + '2'] = {
            'total_count': 101,
            'jobs': [job(99, 'genuine failure', 'failure', steps=1)],
        }
        self.assertIn('SKIP', rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False))
        self.post.assert_not_called()

    def test_incomplete_jobs_cannot_post(self):
        self.responses[self.jobs_path] = {'total_count': len(PR_JOBS) + 1, 'jobs': PR_JOBS}
        with self.assertRaises(ValueError):
            rerun.evaluate(self.api, self.post, PR_RUN, 1, dry_run=False)
        self.post.assert_not_called()

    def test_env_ids_are_validated_before_api(self):
        for key, value in (('RUN_ID', '../42'), ('RUN_ID', '1\n'), ('RUN_ATTEMPT', '0')):
            with self.subTest(key=key, value=value), patch.dict(os.environ, {
                **{'RUN_ID': str(PR_RUN), 'RUN_ATTEMPT': '1', 'DRY_RUN': 'true'},
                key: value,
            }, clear=True), patch.object(rerun, 'evaluate') as evaluate:
                self.assertEqual(rerun.main(), 1)
                evaluate.assert_not_called()
