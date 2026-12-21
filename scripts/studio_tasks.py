"""Bound external OCR/Office calls and keep project snapshots separate from exports."""
from contextlib import contextmanager
import json
from pathlib import Path
import re
import shutil
import subprocess
import threading
import time
import uuid

state = threading.local()
active = {}
lock = threading.Lock()


@contextmanager
def task(key):
    stop = threading.Event()
    with lock:
        active[key] = stop
    state.stop = stop
    try:
        yield
        checkpoint()
    finally:
        del state.stop
        with lock:
            active.pop(key, None)


def cancel(key):
    with lock:
        if key in active:
            active[key].set()


def checkpoint():
    if hasattr(state, 'stop') and state.stop.is_set():
        raise InterruptedError('已取消')


def run(cmd, *, check=True, stdout=None, timeout=180):
    checkpoint()
    deadline = time.monotonic() + timeout
    with subprocess.Popen(cmd, stdout=stdout) as proc:
        try:
            while True:
                checkpoint()
                if time.monotonic() >= deadline:
                    raise TimeoutError(f'处理超过 {timeout} 秒，已停止等待')
                try:
                    output, _ = proc.communicate(timeout=.4)
                    break
                except subprocess.TimeoutExpired:
                    continue
        except BaseException:
            proc.kill()
            proc.communicate()
            raise
        if check and proc.returncode:
            raise subprocess.CalledProcessError(proc.returncode, cmd)
        return subprocess.CompletedProcess(cmd, proc.returncode, output)


def project(root, key):
    return root / uuid.UUID(hex=key).hex


def save(root, item):
    job = project(root, item['id'])
    if not job.is_dir():
        raise ValueError('项目不存在')
    folder = job / 'history'
    folder.mkdir(exist_ok=True)
    now_ms = time.time_ns() // 1000000
    existing = sorted(folder.glob('*.json'))
    created = now_ms
    if existing:
        try:
            prev = json.loads(existing[-1].read_text(encoding='utf8'))
            created = prev.get('created', prev.get('timestamp', now_ms))
        except Exception:
            pass
    snapshot = dict(id=job.name, model=item['model'], name=str(item['name'])[:200],
                    output=str(item.get('output', ''))[:80], created=created, timestamp=now_ms)
    data = json.dumps(snapshot, ensure_ascii=False, allow_nan=False)
    tmp = folder / (uuid.uuid4().hex + '.tmp')
    tmp.write_text(data, encoding='utf8')
    tmp.replace(folder / (str(time.time_ns())+'.json'))
    for old in sorted(folder.glob('*.json'))[:-41]:
        old.unlink()
    return dict(saved=True)


def restore(root):
    items = []
    for job in root.glob('*/history'):
        versions = sorted(job.glob('*.json'))
        if versions and not (job.parent / 'removed').exists():
            entry = json.loads(versions[-1].read_text(encoding='utf8'))
            entry['image'] = (job.parent / 'source.png').is_file()
            items.append(entry)
    return sorted(items, key=lambda item: (item.get('created', item['timestamp']), item['id']))


def storage(root, clean=False):
    # Never remove user imports, the latest export or an active workspace draft.
    size = sum(p.stat().st_size for p in root.rglob('*') if p.is_file())
    candidates = list(root.glob('*.zip'))
    for job in root.iterdir() if root.exists() else []:
        if not re.fullmatch('[a-f0-9]{32}', job.name) or not job.is_dir():
            continue
        runs = sorted((p for p in job.iterdir() if p.is_dir() and
                       re.fullmatch('[a-f0-9]{32}', p.name)), key=lambda p:p.stat().st_mtime)
        latest = next((p for p in reversed(runs) if (p/'score.json').exists()
                       or (p/'result/score.json').exists()), None)
        candidates.extend(p for p in runs if p != latest)
        candidates.extend(sorted((job/'history').glob('*.json'))[:-1])
    if clean:
        for path in candidates:
            if not path.resolve().is_relative_to(root) or path.is_symlink():
                raise ValueError('目录不属于当前工作区')
            if path.is_dir():
                shutil.rmtree(path)
            else:
                path.unlink()
        return storage(root)
    return dict(size=size, count=len(candidates))
