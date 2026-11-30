#!/usr/bin/env python3
"""Find orphaned chat previews and safely remove them on main."""
import json
import logging
import os
from pathlib import Path
import re
import subprocess
import sys

from hf_space_deploy import status_of
from preview_guard import Superseded, delete_preview


REPOSITORY = 'leehack/llamadart'
NAMESPACE = 'leehack'
SPACE_PREFIX = f'{NAMESPACE}/llamadart-chat-pr-'
PR_NUMBER = r'[1-9][0-9]*'
SPACE_ID = re.compile(rf'{SPACE_PREFIX}({PR_NUMBER})')
PR_BATCH_SIZE = 100
MAX_DISCOVERY_REQUESTS = 10
MAX_MATRIX_SIZE = 256


class SweepFailed(Exception):
    def __init__(self, operation, target, error, status=None):
        if status is None:
            status = status_of(error)
        status_text = f'HTTP {status}' if type(status) is int else 'no HTTP status'
        super().__init__(f'{operation} {target} {status_text} {type(error).__name__}')


def pr_is_closed(number, space):
    status = None
    try:
        result = subprocess.run(
            ['gh', 'api', '--include', f'repos/{REPOSITORY}/pulls/{number}'],
            capture_output=True, timeout=30)
        headers, _, body = result.stdout.replace(b'\r\n', b'\n').partition(b'\n\n')
        match = re.match(rb'HTTP/[0-9.]+ ([0-9]{3})(?: |\n|$)', headers)
        status = int(match[1]) if match else None
        if status == 404:
            return False
        result.check_returncode()
        pr = json.loads(body)
        if status != 200 or str(pr['number']) != number or pr['state'] not in ('closed', 'open'):
            raise ValueError('Invalid live PR response')
        return pr['state'] == 'closed'
    except Exception as error:
        raise SweepFailed('read_pr', space, error, status) from None


def read_pr_batch(numbers):
    owner, repo = REPOSITORY.split('/')
    fields = ' '.join(f'pr{number}: pullRequest(number:{number}) {{ number state }}'
                      for number in numbers)
    query = f'{{ repository(owner:"{owner}", name:"{repo}") {{ {fields} }} }}'
    result = subprocess.run(
        ['gh', 'api', 'graphql', '-f', f'query={query}'],
        capture_output=True, timeout=30)
    response = json.loads(result.stdout)
    prs = response['data']['repository']
    if not isinstance(prs, dict):
        raise ValueError('Invalid PR batch response')

    errors = response.get('errors', [])
    if errors:
        # gh exits 1 for a missing pullRequest field even when sibling aliases resolved.
        missing_paths = [['repository', f'pr{number}'] for number in numbers
                         if f'pr{number}' in prs and prs[f'pr{number}'] is None]
        if result.returncode not in (0, 1) or not all(
                error.get('type') == 'NOT_FOUND' and error.get('path') in missing_paths
                for error in errors):
            raise ValueError('GitHub PR batch returned errors')
    else:
        result.check_returncode()

    states = {}
    for number in numbers:
        pr = prs.get(f'pr{number}')
        if (isinstance(pr, dict) and type(pr.get('number')) is int
                and pr['number'] == number and pr.get('state') in ('OPEN', 'CLOSED', 'MERGED')):
            states[number] = pr['state']
    return states


def list_closed_previews(api):
    try:
        candidates = set()
        for space in api.list_spaces(author=NAMESPACE):
            match = SPACE_ID.fullmatch(space.id)
            if match:
                number = int(match[1])
                # An out-of-range GraphQL Int would invalidate the whole query.
                if number <= 2_147_483_647:
                    candidates.add(number)
    except Exception as error:
        raise SweepFailed('list_spaces', NAMESPACE, error) from None

    scan_limit = MAX_DISCOVERY_REQUESTS * PR_BATCH_SIZE
    numbers = sorted(candidates)[:scan_limit]
    if len(candidates) > scan_limit:
        print(f'::warning::Preview sweep reached the {MAX_DISCOVERY_REQUESTS}-request limit. '
              f'{len(candidates) - scan_limit} candidates unqueried.', file=sys.stderr)

    closed = []
    for offset in range(0, len(numbers), PR_BATCH_SIZE):
        batch = numbers[offset:offset + PR_BATCH_SIZE]
        batch_range = f'PRs {batch[0]}–{batch[-1]}'
        try:
            states = read_pr_batch(batch)
        except Exception as error:
            print(f'::warning::{SweepFailed("read_pr_batch", batch_range, error)}', file=sys.stderr)
            continue
        if len(states) < len(batch):
            print(f'::warning::read_pr_batch {batch_range}: '
                  f'{len(batch) - len(states)} unresolved', file=sys.stderr)
        closed.extend(str(number) for number, state in states.items()
                      if state in ('CLOSED', 'MERGED'))
    return closed[:MAX_MATRIX_SIZE]


def delete_closed_preview(api, number):
    if not re.fullmatch(PR_NUMBER, number):
        raise ValueError('Invalid preview PR number')
    space = f'{SPACE_PREFIX}{number}'

    def recheck():
        if not pr_is_closed(number, space):
            raise Superseded()

    try:
        delete_preview(api, space, before=recheck)
    except Superseded:
        return
    except SweepFailed:
        raise
    except Exception as error:
        raise SweepFailed('delete_repo', space, error) from None


def main(args):
    operation = 'preview_sweep'
    try:
        if (os.environ.get('GITHUB_REPOSITORY') != REPOSITORY
                or os.environ.get('GITHUB_REF') != 'refs/heads/main'
                or os.environ.get('GITHUB_EVENT_NAME') not in ('schedule', 'workflow_dispatch')
                or args not in (['list'], ['delete'])):
            raise ValueError('Invalid sweep invocation')
        operation = args[0]
        from huggingface_hub import HfApi
        api = HfApi(token=os.environ['HF_TOKEN'])
        if operation == 'list':
            numbers = list_closed_previews(api)
            with Path(os.environ['GITHUB_OUTPUT']).open('a', encoding='utf-8') as output:
                output.write(f'prs={json.dumps(numbers)}\n')
        else:
            delete_closed_preview(api, os.environ['PREVIEW_PR_NUMBER'])
    except SweepFailed as error:
        raise SystemExit(str(error)) from None
    except Exception as error:
        raise SystemExit(str(SweepFailed(operation, NAMESPACE, error))) from None


if __name__ == '__main__':
    # The CLI reports only sanitized provider failures.
    logging.disable(logging.CRITICAL)
    main(sys.argv[1:])
