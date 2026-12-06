"""Retry a current CI attempt whose only root failures are unacquired jobs."""

import json
import os
import re
import sys
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

API_ROOT = 'https://api.github.com/repos/leehack/llamadart'
MAX_ATTEMPT = 4
PAGE_SIZE = 100
ACQUISITION = 'was not acquired by Runner'
WORKFLOWS = {
    '.github/workflows/ci.yml': ('ci.yml', 'Test Linux & Web (with Coverage)'),
    '.github/workflows/main_macos.yml': ('main_macos.yml', 'Main macOS result'),
    '.github/workflows/validation_bundles.yml': (
        'validation_bundles.yml', 'Validation bundle result',
    ),
}
WORKFLOW_NAMES = {
    '.github/workflows/ci.yml': 'CI',
    '.github/workflows/validation_bundles.yml': 'Validation bundles',
}


def run_skip_reason(run):
    if run['status'] != 'completed' or run['conclusion'] != 'failure':
        return 'run is not a completed failure'
    if not 1 <= run['run_attempt'] < MAX_ATTEMPT:
        return 'attempt outside retry budget'
    workflow = WORKFLOWS.get(run['path'])
    if workflow is None:
        return 'workflow or event is ineligible'
    event = run['event']
    allowed_events = (
        ('pull_request', 'push') if workflow[0] == 'validation_bundles.yml'
        else ('pull_request', 'push', 'schedule')
    )
    if event not in allowed_events:
        return 'workflow or event is ineligible'
    if workflow[0] == 'main_macos.yml' and (
        run['head_branch'] != 'main' or event not in ('push', 'schedule')
    ):
        return 'Main macOS run is outside main'
    if workflow[0] == 'validation_bundles.yml' and event == 'push' and not (
        run['head_branch'] == 'main'
        or re.fullmatch(r'release/[0-9]+\.[0-9]+\.x', run['head_branch'] or '')
    ):
        return 'Validation bundles push is outside main or a patch release branch'
    if event == 'pull_request' and not re.fullmatch(r'[0-9a-f]{40}', run['head_sha']):
        return 'invalid PR run head'
    return None


def unassigned_cancel(job):
    return (
        job['conclusion'] == 'cancelled'
        and job['steps'] == []
        and job['runner_id'] in (None, 0)
        and job['runner_name'] in (None, '')
    )


def pull_request_skip_reason(run, pull_request, newest_run_id):
    if (pull_request is None or pull_request['state'] != 'open'
            or pull_request['head']['sha'] != run['head_sha']):
        return 'PR is not open on the run head'
    if newest_run_id != run['id']:
        return f'{WORKFLOW_NAMES[run["path"]]} run is superseded'
    return None


def skip_reason(run, jobs, annotations, *, pull_request=None, newest_run_id=None):
    reason = run_skip_reason(run)
    if reason is not None:
        return reason
    workflow, aggregate = WORKFLOWS[run['path']]
    unacquired = False
    for job in jobs:
        if job['status'] != 'completed':
            return 'job snapshot is incomplete'
        if job['conclusion'] in ('success', 'skipped'):
            continue
        if job['name'] == aggregate and job['conclusion'] == 'failure':
            continue
        if not unassigned_cancel(job) or not any(
            ACQUISITION in message for message in annotations.get(job['id'], ())
        ):
            return 'unrelated unsuccessful job'
        unacquired = True
    if not unacquired:
        return 'no unacquired job'
    if run['event'] == 'pull_request':
        return pull_request_skip_reason(run, pull_request, newest_run_id)
    if workflow == 'main_macos.yml' and newest_run_id != run['id']:
        return 'Main macOS run is superseded'
    return None


def list_jobs(api, attempt_path):
    jobs = []
    total = None
    page = 1
    while total is None or len(jobs) < total:
        response = api(f'{attempt_path}/jobs?per_page={PAGE_SIZE}&page={page}')
        count = response['total_count']
        if total is None:
            total = count
        batch = response['jobs']
        if count != total or len(batch) != min(PAGE_SIZE, total - len(jobs)):
            raise ValueError('Incomplete jobs inventory')
        jobs.extend(batch)
        page += 1
    if len({job['id'] for job in jobs}) != total:
        raise ValueError('Duplicate jobs in inventory')
    return jobs


def job_annotations(api, job_id):
    if type(job_id) is not int or job_id < 1:
        raise ValueError('Invalid job ID')
    messages = []
    page = 1
    while True:
        annotations = api(f'/check-runs/{job_id}/annotations?per_page={PAGE_SIZE}&page={page}')
        messages.extend(annotation['message'] for annotation in annotations)
        if len(annotations) < PAGE_SIZE or any(ACQUISITION in message for message in messages):
            return messages
        page += 1


def current_pull_request(api, run):
    references = run['pull_requests']
    if not references and run.get('head_repository'):
        # GitHub can omit PR links for fork runs. Match the source repository
        # as well as its branch, and let the decision verify the current SHA.
        repository = run['head_repository']
        query = urlencode({
            'state': 'open', 'head': f"{repository['owner']['login']}:{run['head_branch']}",
            'per_page': 2,
        })
        references = api(f'/pulls?{query}')
        if len(references) != 1 or references[0]['head']['repo']['id'] != repository['id']:
            return None
    if len(references) != 1:
        return None
    number = references[0]['number']
    if type(number) is not int or number < 1:
        raise ValueError('Invalid PR number')
    return api(f'/pulls/{number}')


def latest_run_id(api, workflow, **filters):
    query = urlencode({**filters, 'per_page': 1})
    runs = api(f'/actions/workflows/{workflow}/runs?{query}')['workflow_runs']
    return runs[0]['id'] if runs else None


def evaluate(api, post, run_id, attempt, *, dry_run):
    run_path = f'/actions/runs/{run_id}'
    run = api(run_path)
    if run['id'] != run_id or run['run_attempt'] != attempt:
        return 'SKIP: attempt is no longer current'
    reason = run_skip_reason(run)
    if reason is not None:
        return f'SKIP: {reason}'
    jobs = list_jobs(api, f'{run_path}/attempts/{attempt}')
    annotations = {
        job['id']: job_annotations(api, job['id'])
        for job in jobs if unassigned_cancel(job)
    }
    workflow, _ = WORKFLOWS[run['path']]
    pull_request = None
    newest = None
    if run['event'] == 'pull_request':
        pull_request = current_pull_request(api, run)
        newest = latest_run_id(api, workflow, head_sha=run['head_sha'], event='pull_request')
    elif workflow == 'main_macos.yml':
        newest = latest_run_id(api, workflow, branch='main')
    reason = skip_reason(run, jobs, annotations, pull_request=pull_request, newest_run_id=newest)
    if reason is not None:
        return f'SKIP: {reason}'
    if not dry_run:
        current = api(run_path)
        if (current['id'] != run_id or current['run_attempt'] != attempt
                or run_skip_reason(current) is not None):
            return 'SKIP: attempt is no longer current'
        if run['event'] == 'pull_request':
            newest = latest_run_id(api, workflow, head_sha=run['head_sha'], event='pull_request')
            # A rerun for the old head can cancel the new head's CI, so read the PR last.
            pull_request = current_pull_request(api, run)
            reason = pull_request_skip_reason(run, pull_request, newest)
            if reason is not None:
                return f'SKIP: {reason}'
        post(f'{run_path}/rerun-failed-jobs')
    return 'RERUN'


def request(path, *, method='GET'):
    request = Request(
        API_ROOT + path, method=method,
        headers={'Accept': 'application/vnd.github+json'},
    )
    request.add_unredirected_header('Authorization', 'Bearer ' + os.environ['GITHUB_TOKEN'])
    with urlopen(request, timeout=10) as response:
        if method == 'GET':
            return json.load(response)
        if response.status != 201:
            raise ValueError('Unexpected rerun response status')
    return None


def positive_id(name):
    value = os.environ.get(name, '')
    if not re.fullmatch(r'[1-9][0-9]{0,19}', value):
        raise ValueError(f'{name} must be a positive decimal ID')
    return int(value)


def main():
    try:
        run_id = positive_id('RUN_ID')
        attempt = positive_id('RUN_ATTEMPT')
        mode = os.environ.get('DRY_RUN')
        if mode not in ('true', 'false'):
            raise ValueError('DRY_RUN must be true or false')
        decision = evaluate(
            request, lambda path: request(path, method='POST'),
            run_id, attempt, dry_run=mode == 'true',
        )
    except HTTPError as error:
        print(f'GitHub API request failed with HTTP {error.code}', file=sys.stderr)
        return 1
    except (OSError, KeyError, TypeError, ValueError) as error:
        print(f'Could not evaluate rerun: {error}', file=sys.stderr)
        return 1
    print(f'{decision} (run {run_id}, attempt {attempt}, dry_run={mode})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
