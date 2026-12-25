#!/usr/bin/env python3
"""Separate native synthetic experiment. Does not change frozen M3.3 files."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.request

import m33_models as frozen
from dot_score_retrieval import score
from dot_review_dataset import read_dataset, query_only, review_result

ROOT = Path(__file__).resolve().parents[1]
RELEASE = '0.40.25'
ARCHIVE_SHA = '156f23311c9c6fe4c103f9f8dcbb9333856993d670991ab77205cfe23eadd988'
HOLDOUT_SHA = 'b57812fa6e5fa1c1e75e9bb41c9311f43c300bb5ce13e7b0b7fbed26c6720bfa'
SECOND_SHA = 'a615e0c1ea5bc7449ca0a26f5998cd21e5a030ef5d4fdbd628e1b5b827f067e5'
THIRD_SHA = '45e2918d9a511bfe140c1c58a77da5ab35af9b77af359691d26247d9c32a1f2b'
PORT = 11438
TAG = 'embeddinggemma:300m'


def digest(path):
    with path.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def request(path, body=None):
    url = f'http://127.0.0.1:{PORT}/api/{path}'
    req = urllib.request.Request(url, data=None if body is None else json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req, timeout=30) as resp:
        return json.load(resp)


def run_test(name, env, log):
    with log.open('w') as stream:
        result = subprocess.run(['bash', 'scripts/test.sh', '--no-parallel', '--filter', name], cwd=ROOT, env=env,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=900)
    output = log.read_text()
    print(output, flush=True)
    if result.returncode:
        raise RuntimeError(f'{name} failed: {result.returncode}')
    return output


def review_test(dataset, work, test_env, candidate, corpus_sha, smoke=False):
    # The test receives questions and facts only, never the source labels.
    query_path=work / 'review-queries.json'
    with query_path.open('x') as f:
        json.dump(query_only(dataset), f, ensure_ascii=False)
    query_path.chmod(0o600)
    output=run_test('DotFirstPersonHybridTests',
                    dict(test_env, MAIN_DOT_DATASET='review', MAIN_DOT_REVIEW_INPUT=str(query_path)),
                    work/'review.log')
    result=review_result(dataset, output, candidate=candidate, corpus_sha=corpus_sha,
                         model=frozen.PINS[TAG], smoke=smoke)
    result.update(runtime=RELEASE, runtime_archive_sha256=ARCHIVE_SHA)
    return result


def main():
    p=argparse.ArgumentParser()
    p.add_argument('--review-dataset', type=Path)
    p.add_argument('--sha256')
    p.add_argument('--candidate')
    p.add_argument('--output', type=Path)
    p.add_argument('--validate-only', action='store_true')
    args=p.parse_args()
    review=None
    if args.review_dataset:
        os.umask(0o077)
        if not args.sha256 or not args.candidate or (not args.validate_only and not args.output):
            p.error('review requires --sha256, --candidate, and --output (or --validate-only)')
        head=subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()
        if head!=args.candidate or subprocess.check_output(['git','status','--porcelain'],cwd=ROOT).strip():
            raise RuntimeError('review requires a clean checkout of the exact candidate')
        review=read_dataset(args.review_dataset,args.sha256,args.candidate)
        if args.validate_only:
            print('REVIEW_SCHEMA_OK', args.sha256, 'facts',len(review['facts']),'cases',len(review['cases']))
            return
        output_path=args.output.resolve()
        if output_path.exists() or output_path.is_relative_to(ROOT.resolve()):
            raise RuntimeError('choose a new output file outside the repository')
    elif args.validate_only or args.sha256 or args.candidate or args.output:
        p.error('review arguments require --review-dataset')
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise RuntimeError('native Apple Silicon only')
    holdout = ROOT / 'docs/DOT_M33_FIRST_PERSON_HOLDOUT.json'
    old = ROOT / 'docs/M3.3_MEMORY_BLIND.json'
    third_holdout = ROOT / 'docs/DOT_M33_THIRD_HOLDOUT.json'
    if digest(third_holdout) != THIRD_SHA:
        raise RuntimeError('third corpus changed')
    second_holdout = ROOT / 'docs/DOT_M33_SECOND_HOLDOUT.json'
    if digest(second_holdout) != SECOND_SHA:
        raise RuntimeError('second corpus changed')
    if digest(holdout) != HOLDOUT_SHA:
        raise RuntimeError('holdout changed')
    if digest(old) != '4fab38fbd3e1baad0663f55d30273f87737e16b49dbea51c2f686efa9ddcbe4b':
        raise RuntimeError('historical corpus changed')
    # Entire isolated staging directory is discarded; never reuse an existing profile.
    with tempfile.TemporaryDirectory(prefix='main-dot-hybrid-') as name:
        work = Path(name)
        home = work / 'home'; home.mkdir(mode=0o700)
        models = work / 'models'; (models / 'blobs').mkdir(parents=True)
        binary_dir = work / 'bin'; binary_dir.mkdir()
        archive = work / 'ollama-darwin.tgz'
        url = f'https://github.com/ollama/ollama/releases/download/v{RELEASE}/ollama-darwin.tgz'
        subprocess.run(['/usr/bin/curl','-q','--proto','=https','-fsSL','--retry','2','--max-time','180',url,'-o',str(archive)], check=True)
        if digest(archive) != ARCHIVE_SHA:
            raise RuntimeError('runtime archive changed')
        subprocess.run(['tar','-xzf',str(archive),'-C',str(binary_dir)], check=True)
        binary = binary_dir / 'ollama'
        print('PINNED_RUNTIME', RELEASE, ARCHIVE_SHA, 'binary', digest(binary), flush=True)
        # Reuse the unmodified frozen manifest/layer verification in a disposable location.
        frozen.LOCAL = work; frozen.BUILD = work / 'stage'; frozen.BUILD.mkdir()
        frozen.weights(TAG)
        env = dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(home), TMPDIR=str(work)+'/',
                   OLLAMA_MODELS=str(models), OLLAMA_HOST=f'127.0.0.1:{PORT}', OLLAMA_NO_CLOUD='1',
                   OLLAMA_CONTEXT_LENGTH='2048', OLLAMA_NUM_PARALLEL='1', OLLAMA_MAX_LOADED_MODELS='1',
                   OLLAMA_KEEP_ALIVE='2m', OLLAMA_NOPRUNE='1', NO_PROXY='127.0.0.1,localhost')
        with socket.socket() as test:
            test.bind(('127.0.0.1', PORT))
        runtime_log = work / 'runtime.log'
        with runtime_log.open('wb') as stream:
            proc = subprocess.Popen([str(binary),'serve'], cwd=work, env=env, stdout=stream, stderr=stream)
            try:
                for _ in range(120):
                    if proc.poll() is not None:
                        raise RuntimeError('runtime exited')
                    try:
                        if request('version')['version'] != RELEASE:
                            raise RuntimeError('unexpected runtime version')
                        break
                    except OSError:
                        time.sleep(.25)
                else:
                    raise RuntimeError('runtime unavailable')
                tags = [m for m in request('tags')['models'] if m['name'] == TAG]
                if len(tags) != 1 or tags[0]['digest'] != frozen.PINS[TAG]:
                    raise RuntimeError('model digest mismatch')
                warm = request('embed', {'model':TAG,'input':['task: search result | query: Синтетическая проверка'],
                                         'truncate':False,'options':{'num_ctx':2048}})
                if len(warm['embeddings']) != 1 or len(warm['embeddings'][0]) != 768:
                    raise RuntimeError('invalid embedding')
                print('REAL_EMBEDDING_OK', tags[0]['digest'], flush=True)
                # Test processes inherit CI toolchain but never runtime profile credentials.
                test_env = dict(os.environ, MAIN_M33_RUN='final', M33_OFFSET='0', MAIN_DOT_HYBRID='1', NO_PROXY='127.0.0.1,localhost')
                test_env.pop('MAIN_DOT_REVIEW_INPUT', None)
                if review is not None:
                    review_env=dict(env, MAIN_DOT_HYBRID='1')
                    if os.environ.get('DEVELOPER_DIR'):
                        review_env['DEVELOPER_DIR']=os.environ['DEVELOPER_DIR']
                    result=review_test(review, work, review_env, args.candidate,args.sha256)
                    with output_path.open('x') as f:
                        json.dump(result,f,ensure_ascii=False,indent=2)
                    output_path.chmod(0o600)
                    print('REVIEW_METRICS',json.dumps(result['metrics'],ensure_ascii=False),flush=True)
                    if not result['gate_passed']:
                        raise RuntimeError('review metric gate failed; local result saved')
                    return
                incomplete = False
                failed = False
                # Exercise the actual pinned runtime overflow path in the same
                # isolated synthetic environment; do not run it in private
                # review mode or start another server.
                try:
                    run_test('DotEmbeddingRecoveryTests',
                             dict(test_env, MAIN_DOT_LIVE_OVERFLOW='1'),
                             work/'embedding-recovery.log')
                    print('EMBEDDING_RECOVERY_NATIVE_OK', flush=True)
                except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
                    print('EMBEDDING_RECOVERY_NATIVE INCOMPLETE', str(e), flush=True)
                    incomplete = True
                # Run each diagnostic independently, even if a different corpus is incomplete.
                for name, dataset, marker, test, setting, gate in [
                    ('RETROSPECTIVE', old, 'RETRIEVE33', 'GuardedSearchTests', 'first', False),
                    ('FIRST_PERSON_DEVELOPMENT', holdout, 'DOTRETRIEVE', 'DotFirstPersonHybridTests', 'first', True),
                    ('SECOND_DEVELOPMENT', second_holdout, 'DOTRETRIEVE', 'DotFirstPersonHybridTests', 'second', True),
                    ('THIRD_HOLDOUT', third_holdout, 'DOTRETRIEVE', 'DotFirstPersonHybridTests', 'third', True),
                ]:
                    try:
                        output = run_test(test, dict(test_env, MAIN_DOT_DATASET=setting), work/(name+'.log'))
                        result = score(json.loads(dataset.read_text()), output, marker)
                        print(name, json.dumps(result, ensure_ascii=False), flush=True)
                        failed |= gate and not result['passed']
                    except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
                        print(name, 'INCOMPLETE', str(e), flush=True)
                        incomplete = True
                # Exercise external-file route with an already opened subset.
                try:
                    opened=json.loads(holdout.read_text())
                    positives=[c for c in opened['cases'] if c['ids']][:6]
                    negatives=[c for c in opened['cases'] if not c['ids']][:6]
                    smoke={'facts':opened['facts'],'cases':positives+negatives}
                    head=subprocess.check_output(['git','rev-parse','HEAD'],cwd=ROOT,text=True).strip()
                    smoke_sha=hashlib.sha256(json.dumps(smoke,ensure_ascii=False,sort_keys=True).encode()).hexdigest()
                    result=review_test(smoke,work,test_env,head,smoke_sha,smoke=True)
                    result['opened_parent_sha256']=HOLDOUT_SHA
                    print('REVIEW_FORMAT_SMOKE',json.dumps(result,ensure_ascii=False),flush=True)
                except (RuntimeError, ValueError, subprocess.TimeoutExpired) as e:
                    print('REVIEW_FORMAT_SMOKE INCOMPLETE',str(e),flush=True)
                    incomplete=True
                if incomplete or failed:
                    raise RuntimeError('hybrid diagnostic incomplete or gate failed')
            finally:
                proc.terminate()
                try:
                    proc.wait(timeout=20)
                except subprocess.TimeoutExpired:
                    proc.kill(); proc.wait()
                # Print only synthetic runtime diagnostics, not user data; limited length.
                print('RUNTIME_TAIL', runtime_log.read_text(errors='replace')[-3000:], flush=True)


if __name__ == '__main__':
    main()
