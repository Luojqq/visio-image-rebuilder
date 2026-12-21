"""Local-only browser workbench for image reconstruction and Visio export."""
import argparse
import json
import re
import shutil
import subprocess

if __package__:
    from . import studio_tasks as tasks
else:
    import studio_tasks as tasks
import threading
import uuid
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
from pathlib import Path
from urllib.parse import urlsplit
from zipfile import ZipFile, ZIP_DEFLATED

import numpy as np
from PIL import Image, ImageOps

if __package__:
    from .image_to_diagram import parse
    from .visual_correct import correct
    from .visual_score import compare, evaluate_models
else:
    from image_to_diagram import parse
    from visual_correct import correct
    from visual_score import compare, evaluate_models

HERE = Path(__file__).resolve().parent
FORMATS = {'png', 'pdf', 'svg', 'pptx'}
LIMIT = 25 * 1024 * 1024
STATIC = {'/editor.js': ('editor.js', 'text/javascript; charset=utf-8'),'/': ('index.html', 'text/html; charset=utf-8'),
          '/app.js': ('app.js', 'text/javascript; charset=utf-8'),
          '/style.css': ('style.css', 'text/css; charset=utf-8')}
worker = threading.Lock()


def write_model(path, model):
    path.write_text(json.dumps(model, ensure_ascii=False, indent=2, allow_nan=False), encoding='utf-8')


def recognize(root, data, language):
    if language not in ('en-US', 'zh-CN', 'off'):
        raise ValueError('请选择支持的 OCR 语言')
    with Image.open(BytesIO(data), formats=['PNG', 'JPEG', 'WEBP', 'BMP']) as image:
        if image.width * image.height > 24000000:
            raise ValueError('图片超过 2400 万像素')
        rgba = ImageOps.exif_transpose(image).convert('RGBA')
        rgb = Image.new('RGB', rgba.size, 'white')
        rgb.paste(rgba, mask=rgba.getchannel('A'))
    model = parse(np.asarray(rgb), None if language == 'off' else language)
    job = root / uuid.uuid4().hex
    job.mkdir(parents=True)
    rgb.save(job / 'source.png')
    write_model(job / 'draft.json', model)
    return dict(id=job.name, model=model)


def process(root, request):
    job = root / uuid.UUID(hex=request['id']).hex
    source = job / 'source.png'
    if not job.is_dir() or (request.get('correct') and not source.is_file()):
        raise ValueError('任务不存在，请重新添加图片')
    model = request['model']
    formats = set(request.get('formats', []))
    if not formats <= FORMATS:
        raise ValueError('不支持的导出格式')
    run = job / uuid.uuid4().hex
    run.mkdir()
    if request.get('correct'):
        write_model(run / 'input.json', model)
        result = run / 'result'
        correct(run / 'input.json', source, result, rounds=1)
        model = json.loads((result / 'diagram.json').read_text(encoding='utf-8-sig'))
    else:
        result = run
        write_model(result / 'diagram.json', model)
        cmd = ['pwsh', '-NoProfile', '-File', str(HERE / 'visio_rebuild_scaffold.ps1'),
               '-DiagramPath', str(result / 'diagram.json'), '-VsdxPath', str(result / 'diagram.vsdx'),
               '-ExportFormats', ','.join(sorted(formats | {'png'}))]
        tasks.run(cmd, check=True, stdout=subprocess.DEVNULL)
    tasks.checkpoint()
    metrics = compare(source, result / 'diagram.png', model=model) if source.exists() else {'score': None}
    write_model(result / 'score.json', metrics)
    files = {}
    for path in result.iterdir():
        if path.is_file() and path.suffix in {'.json', '.vsdx', '.png', '.pdf', '.pptx', '.svg'}:
            files[path.name] = '/files/' + path.relative_to(root).as_posix()
    alias = re.sub(r'[^\w.-]', '_', str(request.get('output', '')))[:80].strip('.')
    if alias and alias.casefold() != 'diagram':
        for filename in list(files):
            if filename.startswith('diagram.'):
                shutil.copyfile(result / filename, result / (alias + Path(filename).suffix))
    return dict(model=model, files=files, revision=run.name, corrected=result != run,
                score=metrics['score'], quality=metrics, folder=str(result))


def bundle(root, items):
    """Bundle completed revisions only. Paths are constructed from server-issued IDs."""
    if not items:
        raise ValueError('请先导出图片')
    archive = root / (uuid.uuid4().hex + '.zip')
    with ZipFile(archive, 'w', ZIP_DEFLATED) as output:
        for index, item in enumerate(items, 1):
            folder = root / uuid.UUID(hex=item['id']).hex / uuid.UUID(hex=item['revision']).hex
            if item['corrected']:
                folder /= 'result'
            if not (folder / 'score.json').is_file():
                raise ValueError('导出结果不完整')
            name = re.sub(r'[^\w.-]', '_', item['name'])[:64].rstrip('.')
            for path in folder.iterdir():
                if path.stem in ('diagram','report','difference','score','before') and path.is_file() and path.suffix in {'.json', '.vsdx', '.png', '.pdf', '.pptx', '.svg'}:
                    filename = name + path.suffix if path.stem == 'diagram' and item.get('custom') and name else path.name
                    output.write(path, f'{index:03d}-{name}/{filename}')
    return dict(url='/files/' + archive.name)


class Handler(BaseHTTPRequestHandler):
    def send_data(self, data, mime='application/json; charset=utf-8', code=200):
        self.send_response(code)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Content-Security-Policy', "default-src 'self'; img-src 'self' blob:; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.headers.get('Host') != self.server.address:
            return self.send_error(403)
        path = urlsplit(self.path).path
        if path in STATIC:
            name, mime = STATIC[path]
            return self.send_data((HERE / 'studio' / name).read_bytes(), mime)
        if path == '/workspace':
            return self.send_data(json.dumps(tasks.restore(self.server.root)).encode())
        if path == '/example':
            return self.send_data((HERE.parent / 'examples/pid-source.png').read_bytes(), 'image/png')
        if path.startswith('/files/'):
            target = (self.server.root / path[7:]).resolve()
            if target.is_relative_to(self.server.root) and target.is_file():
                mime = 'image/png' if target.suffix == '.png' else 'application/octet-stream'
                return self.send_data(target.read_bytes(), mime)
        self.send_error(404)

    def do_POST(self):
        if (self.headers.get('Host') != self.server.address or
                self.headers.get('Origin') != 'http://' + self.server.address or
                self.headers.get('X-Studio') != '1'):
            return self.send_error(403)
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= LIMIT:
                raise ValueError('请选择小于 25 MB 的非空文件')
            data = self.rfile.read(length)
            root = self.server.root
            if self.path == '/cancel':
                tasks.cancel(json.loads(data)['key'])
                return self.send_data(b'{}')
            if self.path == '/save':
                with tasks.lock:
                    return self.send_data(json.dumps(tasks.save(root, json.loads(data))).encode())
            with worker, tasks.task(self.headers.get('X-Task') or uuid.uuid4().hex):
                if self.path.startswith('/parse/'):
                    reply = recognize(self.server.root, data, self.path[7:])
                elif self.path == '/import':
                    model = json.loads(data)
                    job = root / uuid.uuid4().hex
                    job.mkdir(parents=True)
                    write_model(job / 'draft.json', model)
                    tasks.run(['pwsh', '-NoProfile', '-File', str(HERE / 'check_model.ps1'),
                               str(job / 'draft.json')], stdout=subprocess.DEVNULL)
                    reply = dict(id=job.name, model=model)
                elif self.path == '/history':
                    folder = tasks.project(root, json.loads(data)['id']) / 'history'
                    reply = [json.loads(p.read_text(encoding='utf8')) for p in sorted(folder.glob('*.json'))]
                elif self.path == '/remove':
                    (tasks.project(root, json.loads(data)['id']) / 'removed').touch()
                    reply = {}
                elif self.path == '/storage':
                    with tasks.lock:
                        reply = tasks.storage(root, json.loads(data).get('clean') is True)
                elif self.path == '/bundle':
                    reply = bundle(self.server.root, json.loads(data))
                elif self.path == '/evaluate':
                    payload = json.loads(data)
                    reply = evaluate_models(payload['model'], payload['reference'])
                elif self.path == '/export':
                    reply = process(self.server.root, json.loads(data))
                else:
                    return self.send_error(404)
        except Exception as exc:
            if self.path == '/import':
                reason = 'JSON 项目无效，请检查画布、节点和连线，需 PowerShell 7.5+'
            elif isinstance(exc, subprocess.CalledProcessError):
                reason = ('OCR 失败，请检查语言包或选择仅图形' if exc.cmd[0] == 'powershell.exe'
                          else 'Office 导出失败，请检查 Visio、PowerPoint 和启动窗口日志')
            else:
                reason = str(exc)
            return self.send_data(json.dumps(dict(error=reason)).encode(), code=400)
        self.send_data(json.dumps(reply, allow_nan=False).encode())


def server(port=0, output=None):
    http = ThreadingHTTPServer(('127.0.0.1', port), Handler)
    http.address = '127.0.0.1:' + str(http.server_port)
    http.root = (output or HERE.parent / 'outputs/studio/workspace').resolve()
    return http


if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('--port', type=int, default=0)
    cli.add_argument('--no-browser', action='store_true')
    args = cli.parse_args()
    with server(args.port) as app:
        url = 'http://' + app.address
        print(url, flush=True)
        print('Output:', app.root, flush=True)
        if not args.no_browser:
            webbrowser.open(url)
        try:
            app.serve_forever()
        except KeyboardInterrupt:
            pass
