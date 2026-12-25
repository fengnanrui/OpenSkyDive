"""A conservative, data-only reviewer. The token never reaches a PR checkout."""
import base64
import json
import os
import re
import unicodedata
import urllib.request as http
from pathlib import Path

REPO = 'fengnanrui/OpenSkyDive'
DOCS = {'README.md', 'docs/PORTS.md', 'CONTRIBUTING.md'}
SECRET = re.compile(r'-----BEGIN [A-Z ]*PRIVATE KEY-----|(?:sk-|gh[pousr]_|github_pat_)[\w-]{24,}')


def api(path, method='GET', **data):
    request = http.Request('https://api.github.com/repos/' + REPO + '/' + path,
                           json.dumps(data).encode() if data else None,
                           {'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                            'Content-Type': 'application/json'}, method=method)
    with http.urlopen(request, timeout=20) as response:
        return json.load(response)


def tree(sha):
    result = api(f'git/trees/{sha}?recursive=1')
    if result['truncated']:
        raise ValueError('Incomplete repository tree')
    return {item['path']: (item['mode'], item['sha']) for item in result['tree'] if item['type'] != 'tree'}


def text(sha):
    blob = api('git/blobs/' + sha)
    if blob['encoding'] != 'base64' or blob['size'] > 160000:
        raise ValueError('Large or binary file')
    return base64.b64decode(blob['content']).decode('utf-8')


def typography(old, new):
    # Only change spaces between CJK and English words in prose. Preserve
    # Markdown, indentation, literals, links, numbers and all punctuation.
    def normalize(s):
        return re.sub(r'(?<=[\u4e00-\u9fff]) (?=[a-zA-Z])|(?<=[a-zA-Z]) (?=[\u4e00-\u9fff])', '', s)
    if old == new or normalize(old) != normalize(new):
        return False
    fenced = False
    for before, after in zip(old.split('\n'), new.split('\n')):
        if re.match(r'\s*(?:```|~~~)', before):
            fenced = not fenced
        if before != after and (fenced or re.search(r'^ |`|[<>\[\]{}\\/]|://', before + after)):
            return False
    return True


def decide(base, head, count, get=text):
    files = [f for f in base.keys() | head.keys() if base.get(f) != head.get(f)]
    if len(files) != count or not 1 <= count <= 40:
        return 'manual'
    simple = True
    for path in files:
        if (not re.fullmatch(r'[A-Za-z0-9_./-]+', path) or path.startswith('.') or
                path not in head or head[path][0] != '100644' and head[path][0] != '100755' or
                (path in base and base[path][0] != head[path][0]) or
                not path.endswith(('.md', '.swift', '.cs', '.java', '.js', '.txt', '.xml', '.py', '.sh', '.cmd'))):
            return 'manual'
        new = get(head[path][1])
        if SECRET.search(new) or any(unicodedata.category(c) in ('Cf', 'Cc') and c not in '\t\r\n' for c in new):
            return 'manual'
        if path not in DOCS or path not in base or not typography(get(base[path][1]), new):
            simple = False
    return 'format' if simple else 'review'


def main():
    number = int(os.environ['PR_NUMBER'])
    path = f'pulls/{number}'
    pr = api(path)
    if pr['state'] != 'open' or pr['draft'] or pr['base']['ref'] != 'main':
        return
    sha, base = pr['head']['sha'], pr['base']['sha']
    if base != os.environ['GITHUB_SHA']:
        raise ValueError('Base moved. Re-run on main.')
    result = decide(tree(base), tree(sha), pr['changed_files'])
    event = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
    owner = REPO.split('/')[0]
    # A stale label must never authorize a later push.
    authorized = (event.get('action') == 'labeled' and event['label']['name'] == 'merge-reviewed'
                  and event['sender']['login'] == owner and event['pull_request']['head']['sha'] == sha)
    reviews = api(path + '/reviews?per_page=100')
    checks = api('commits/' + sha + '/check-runs?per_page=100')
    statuses = api('commits/' + sha + '/status?per_page=100')
    can_merge = ((result == 'format' or (result == 'review' and authorized)) and
                 len(reviews) < 100 and not any(r['state'] == 'CHANGES_REQUESTED' for r in reviews) and
                 checks['total_count'] == len(checks['check_runs']) and
                 all(c['conclusion'] == 'success' for c in checks['check_runs']) and
                 (not statuses['total_count'] or statuses['state'] == 'success'))
    reason = {'format': 'Only prose spacing changed.', 'review': 'Content changes require owner review.',
              'manual': 'Manual handling required for this change.'}[result]
    print(result, sha, 'eligible' if can_merge else 'held')
    if not any(r['user']['login'] == 'github-actions[bot]' and r['commit_id'] == sha for r in reviews):
        api(path + '/reviews', 'POST', event='COMMENT', commit_id=sha,
            body='OpenSkyDive review · ' + reason + ' See CONTRIBUTING.md for merge criteria.')
    if not can_merge:
        return
    latest = api(path)
    if (latest['head']['sha'] != sha or latest['base']['sha'] != base or latest['draft']
            or latest['state'] != 'open' or latest['mergeable_state'] != 'clean'):
        raise ValueError('Changed or non-clean PR')
    merged = api(path + '/merge', 'PUT', sha=sha, merge_method='squash',
                 commit_title=f'Merge reviewed contribution #{number}', commit_message='')
    if not merged['merged']:
        raise ValueError('Merge refused')
    print('Merged', merged['sha'])


if __name__ == '__main__':
    main()
