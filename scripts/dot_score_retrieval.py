#!/usr/bin/env python3
"""Score complete synthetic logs. Clarifications are not correct empty replies."""
import argparse
import json
from pathlib import Path
import re


def score(dataset, log, marker):
    cases = dataset['cases']
    predictions = {}
    pattern = re.compile(r'^' + re.escape(marker) + r' (\d+) (\d+) ([01]) (\[.*\])$', re.M)
    for match in pattern.finditer(log):
        i, us, clarify = map(int, match.groups()[:3])
        ids = json.loads(match[4])
        if i in predictions or i >= len(cases) or len(ids) > 4 or len(set(ids)) != len(ids):
            raise ValueError('duplicate index or invalid prediction')
        if any(isinstance(v, bool) or not isinstance(v, int) or not 0 <= v < len(dataset['facts']) for v in ids):
            raise ValueError('unknown evidence index')
        predictions[i] = (set(ids), bool(clarify), us)
    if set(predictions) != set(range(len(cases))):
        raise ValueError(f'incomplete run: {len(predictions)}/{len(cases)}')
    tp = wanted = returned = positive_returned = empty = negatives = exact = 0
    errors = []
    groups = {}
    for i, case in enumerate(cases):
        target = set(case['ids'])
        actual, clarification, us = predictions[i]
        true = len(target & actual)
        match = target == actual and not clarification
        tp += true; wanted += len(target); returned += len(actual); exact += match
        if target:
            positive_returned += len(actual)
        else:
            negatives += 1
            empty += match
        group = groups.setdefault(case['group'], dict(n=0, tp=0, expected=0, returned=0, exact=0))
        group['n'] += 1; group['tp'] += true; group['expected'] += len(target); group['returned'] += len(actual); group['exact'] += match
        if not match:
            errors.append(dict(index=i, expected=sorted(target), actual=sorted(actual), clarification=clarification))
    precision = tp / positive_returned if positive_returned else 0
    overall = tp / returned if returned else 0
    recall = tp / wanted if wanted else 0
    correct_empty = empty / negatives if negatives else 0
    return dict(n=len(cases), tp=tp, expected=wanted, returned=positive_returned, precision=precision, overallPrecision=overall, falseRows=returned-positive_returned,
                recall=recall, correctEmpty=correct_empty, correctEmptyCount=empty, negatives=negatives,
                exact=exact, passed=precision >= .85 and recall >= .90 and correct_empty >= .90,
                groups=groups, errors=errors, overallSafetyPrecisionPassed=overall >= .85)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('dataset', type=Path); p.add_argument('log', type=Path)
    p.add_argument('--marker', default='DOTRETRIEVE'); p.add_argument('--gate', action='store_true')
    args = p.parse_args()
    result = score(json.loads(args.dataset.read_text()), args.log.read_text(), args.marker)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    if args.gate and not result['passed']:
        raise SystemExit(1)
