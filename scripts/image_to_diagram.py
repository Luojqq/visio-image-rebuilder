"""Convert a light-background block diagram to editable Visio JSON locally."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
import subprocess
import tempfile

import cv2 as cv
import numpy as np
from PIL import Image, ImageOps

INK = '#242021'
PEN = dict(stroke=INK, linePt=0.72)


def strokes(mask, gap=0, length=17):
    """Find straight runs as (vertical, start, end, fixed coordinate)."""
    for vertical, strip in enumerate((mask, mask.T)):
        if gap:
            strip = cv.morphologyEx(strip, cv.MORPH_CLOSE, np.ones((1, gap), np.uint8))
        strip = cv.morphologyEx(strip, cv.MORPH_OPEN, np.ones((1, length), np.uint8))
        for contour in cv.findContours(strip, cv.RETR_EXTERNAL, cv.CHAIN_APPROX_SIMPLE)[0]:
            x, y, w, h = cv.boundingRect(contour)
            if h <= 6:
                yield vertical, x, x + w - 1, y + (h - 1) // 2


def rectangles(mask, lines):
    boxes = []

    def add(x, y, w, h, **attrs):
        bounds = [x, y, w, h]
        if not any(max(abs(a-b) for a, b in zip(bounds, box['bounds'])) <= 4 for box in boxes):
            boxes.append(dict(type='rectangle', bounds=bounds, fill='none', **PEN, **attrs))

    # Inner contours survive even when external arrows touch a border.
    for c in cv.findContours(mask, cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE)[0]:
        x, y, w, h = cv.boundingRect(c)
        if w < 26 or h < 18 or cv.contourArea(c, oriented=True) < 0.87*w*h:
            continue
        corner = min(8, w//5, h//5)
        inset = np.min((c[:, 0, 0] - x) + (c[:, 0, 1] - y))
        add(x, y, w-1, h-1, **({'roundPx': corner} if inset >= 3 else {}))

    # Match four sides independently for broken, dashed or intersected frames.
    for dashed, runs in [(False, lines), (True, list(strokes(mask, 7, 41)))]:
        horizontal, vertical = [], []
        for axis, start, end, pos in runs:
            if dashed:
                strip = (mask.T if axis else mask)[max(0, pos-1):pos+2, start:end+1]
                ink = strip.max(axis=0) > 0
                if not 0.42 <= ink.mean() <= 0.92 or np.count_nonzero(np.diff(ink)) < 6:
                    continue
            (vertical if axis else horizontal).append((start, end, pos))
        tol = 7 if dashed else 3
        for left, right, top in horizontal:
            sides = [(x, b) for a, b, x in vertical if abs(a-top) <= tol and
                     min(abs(x-left), abs(x-right)) <= tol]
            if len(sides) < 2:
                continue
            for a, b, bottom in horizontal:
                if bottom-top < 18 or abs(a-left) > tol or abs(b-right) > tol:
                    continue
                if all(any(abs(x-u) <= tol and abs(v-bottom) <= tol for x, v in sides)
                       for u in (left, right)):
                    add(left, top, right-left, bottom-top, **({'dash': 2} if dashed else {}))
    boxes.sort(key=lambda b: (-b['bounds'][2]*b['bounds'][3], b['bounds'][1], b['bounds'][0]))
    for i, box in enumerate(boxes):
        box['id'] = f'box{i+1}'
    return boxes


def wires(lines, boxes):
    for axis, start, end, pos in lines:
        for box in boxes:
            x, y, w, h = box['bounds']
            if axis:
                x, y, w, h = y, x, h, w
            if min(abs(pos-y), abs(pos-y-h)) <= 3 and start >= x-6 and end <= x+w+6:
                break
        else:
            yield ((pos, start), (pos, end)) if axis else ((start, pos), (end, pos))


def routes(runs):
    """Split at T junctions, keeping crossings with no endpoint independent."""
    graph = defaultdict(set)
    for p, q in runs:
        axis = int(p[0] == q[0])
        cross = 1-axis
        cuts = {p[axis], q[axis]}
        for a, b in runs:
            if a[axis] != b[axis]:
                continue
            if not a[cross]-2 <= p[cross] <= b[cross]+2:
                continue
            coord = a[axis]
            # Snap both runs to the same intersection, even when the short
            # leg of a T stops a pixel before reaching the long one.
            if (min(abs(pt[cross]-p[cross]) for pt in (a, b)) > 2 and
                    min(abs(pt[axis]-coord) for pt in (p, q)) > 2):
                continue
            if p[axis]-2 <= coord <= q[axis]+2:
                cuts = {n for n in cuts if abs(n-coord) > 2} | {coord}
        points = [(p[0], v) if axis else (v, p[1]) for v in sorted(cuts)]
        for a, b in zip(points, points[1:]):
            graph[a].add(b)
            graph[b].add(a)

    used = set()
    for first in sorted(graph, key=lambda pt: len(graph[pt]) == 2):
        for second in sorted(graph[first]):
            if (first, second) in used:
                continue
            path = [first, second]
            while True:
                a, b = path[-2:]
                used.update(((a, b), (b, a)))
                if len(graph[b]) != 2 or b == first:
                    break
                path.append(next(n for n in graph[b] if n != a))
            yield path


def has_arrow(mask, tip, other):
    # A triangular tip widens on both sides of the shaft, then narrows.
    x, y = tip
    if x == other[0]:
        mask = mask.T
        x, y = y, x
        other = other[::-1]
    step = 1 if other[0] > x else -1
    widths = []
    for i in range(2, min(14, abs(other[0]-x)//2)):
        col = mask[max(0, y-5):y+6, x+i*step]
        widths.append(np.count_nonzero(col))
    return sum(5 <= w <= 9 for w in widths) >= 2 and min(widths[:3], default=99) <= 4


def connections(mask, boxes, runs):
    height, width = mask.shape
    edges, paths, taps = [], [], {}

    def attach(point, other):
        px, py = point
        vertical = px == other[0]
        candidates = []
        for box in boxes:
            x, y, w, h = box['bounds']
            if not (x-2 <= px <= x+w+2 and y-2 <= py <= y+h+2):
                continue
            dist = min(abs(py-y), abs(py-y-h)) if vertical else min(abs(px-x), abs(px-x-w))
            if dist <= 5:
                ax, ay = (px-x)/w, (py-y)/h
                if vertical:
                    ay = round(ay)
                else:
                    ax = round(ax)
                candidates.append((dist, w*h, box['id'], [min(1, max(0, v)) for v in (ax, ay)]))
        if candidates:
            return min(candidates)[2:]
        if point not in taps:
            x = max(0, min(px-1, width-2))
            y = max(0, min(py-1, height-2))
            taps[point] = dict(id=f'tap{len(taps)+1}', type='rectangle', bounds=[x, y, 2, 2],
                               fill='none', stroke='none', locked=True)
        x, y = taps[point]['bounds'][:2]
        return taps[point]['id'], [(px-x)/2, (py-y)/2]

    for path in routes(runs):
        start, a = attach(path[0], path[1])
        end, b = attach(path[-1], path[-2])
        pen = dict(**PEN, beginArrow=4 if has_arrow(mask, path[0], path[1]) else 0,
                   arrow=4 if has_arrow(mask, path[-1], path[-2]) else 0)
        if start == end:
            paths.append(dict(points=path, **pen))
        else:
            edges.append({'from': start, 'fromAnchor': a, 'to': end, 'toAnchor': b,
                          'via': path[1:-1], **pen})
    active = {edge[k] for edge in edges for k in ('from', 'to')}
    return [tap for tap in taps.values() if tap['id'] in active], edges, paths


def dividers(mask, boxes):
    for a, b in wires(strokes(mask, 7, 81), boxes):
        plane, (x, y), (end, _) = (mask.T, a[::-1], b[::-1]) if a[0] == b[0] else (mask, a, b)
        strip = plane[y, x:end+1]
        margin = plane[max(0, y-4):y+5, x:end+1]
        if np.count_nonzero(margin) > 2.5*np.count_nonzero(strip):
            continue
        changes = np.flatnonzero(np.diff(strip > 0))
        if len(changes) >= 8:
            # A dashed rule has regular intervals. Letters do not.
            intervals = np.diff(changes[::2])
            period = np.median(intervals)
            if period >= 5 and np.mean(np.abs(intervals-period) <= 1) > 0.8:
                yield dict(points=[a, b], dash=2, **PEN)


def recognize(image, language, zoom=3):
    scale = min(zoom, 4000/max(image.shape))
    with tempfile.TemporaryDirectory() as temp:
        png = Path(temp) / 'ocr.png'
        Image.fromarray(cv.resize(image, None, fx=scale, fy=scale, interpolation=cv.INTER_CUBIC)).save(png)
        helper = Path(__file__).with_name('windows_ocr.ps1')
        result = subprocess.run(['powershell.exe', '-NoProfile', '-NonInteractive',
                                 '-ExecutionPolicy', 'Bypass', '-File', str(helper), str(png), language],
                                check=True, stdout=subprocess.PIPE)
        for word in json.loads(result.stdout.decode('utf-8-sig')):
            yield word['text'], [v/scale for v in word['bounds']]


def read_words(clean, original, language):
    words = list(recognize(clean, language))

    def covered(x, y, w, h):
        return any(min(x+w, a+c) > max(x, a) and min(y+h, b+d) > max(y, b)
                   for _, (a, b, c, d) in words)

    # A smaller OCR pass often recovers isolated labels missed at high zoom.
    for word, bounds in recognize(original, language, 1):
        if not covered(*bounds):
            words.append((word, bounds))

    # Look for repeated short annotations without resubmitting text to OCR.
    for word, bounds in words.copy():
        x, y, w, h = map(round, bounds)
        if not (2 <= len(word) <= 4 and word.isalnum() and w >= 12 and h >= 8):
            continue
        patch = original[y:y+h, x:x+w]
        if patch.std() < 15:
            continue
        scores = cv.matchTemplate(original, patch, cv.TM_CCOEFF_NORMED)
        for top, left in np.argwhere(scores > 0.97).tolist():
            if not covered(left, top, w, h):
                words.append((word, [left, top, w, h]))
    return words


def contains(bounds, cx, cy):
    x, y, w, h = bounds
    return x <= cx <= x+w and y <= cy <= y+h


def labels(boxes, words, width, height):
    groups = defaultdict(list)
    for word, (x, y, w, h) in words:
        if not any(ch.isalnum() for ch in word):
            continue
        parent = next((b['id'] for b in reversed(boxes)
                       if contains(b['bounds'], x+w/2, y+h/2)), None)
        groups[parent].append((y+h/2, x, word, y, w, h))

    result = []
    for parent, items in groups.items():
        rows = []
        for cy, x, word, y, w, h in sorted(items):
            if not rows or cy-rows[-1][0] > h*0.55:
                rows.append((cy, []))
            rows[-1][1].append((x, word, y, w, h))

        lines = []
        for _, row in rows:
            right = None
            for x, word, y, w, h in sorted(row):
                if right is None or x-right > 1.5*h:
                    lines.append([x, y, x+w, y+h, word])
                else:
                    prev = lines[-1]
                    prev[1:4] = min(prev[1], y), x+w, max(prev[3], y+h)
                    prev[4] += ' ' + word
                right = x+w

        box = next((b for b in boxes if b['id'] == parent), None)
        if box:
            x, y, w, h = box['bounds']
            has_children = any(b != box and b['bounds'][2] < w and b['bounds'][3] < h and
                               contains(box['bounds'], *b['bounds'][:2]) for b in boxes)
            if not has_children and len(lines) <= 5:
                font = min(0.71*h/len(lines), 0.87*float(np.median([r[3]-r[1] for r in lines])),
                           1.45*w/max(len(r[4]) for r in lines))
                font = round(max(1, min(512, font)), 1)
                box.update(text='\n'.join(r[4] for r in lines), font='Times New Roman',
                           marginPt=0, fontSize=font, lineSpacingPt=font, textColor=INK)
                continue
        for left, top, right, bottom, text in lines:
            pad = min(0.07*(right-left)+3, left, width-right)
            x1, x2 = max(0, int(left-pad)), min(width, int(right+pad+1))
            y1, y2 = max(0, int(top-2)), min(height, int(bottom+3))
            if x2 <= x1 or y2 <= y1:
                continue
            font = round(max(1, min(512, (bottom-top)*0.84)), 1)
            result.append(dict(id=f'text{len(result)+1}', type='text', text=text,
                               bounds=[x1, y1, x2-x1, y2-y1], font='Times New Roman',
                               fontSize=font, marginPt=0, lineSpacingPt=font, textColor=INK,
                               bold=bool(box and top < box['bounds'][1]+box['bounds'][3]*0.25)))
    return result


def parse(image, language='en-US'):
    height, width = image.shape
    if min(height, width) < 2:
        raise ValueError('Image too narrow for diagram detection.')
    mask = (image < 192).astype(np.uint8)*255
    lines = list(strokes(mask))
    boxes = rectangles(mask, lines)
    runs = list(wires(lines, boxes))
    taps, edges, paths = connections(mask, boxes, runs)
    paths.extend(dividers(mask, boxes))
    nodes = boxes + taps
    if language:
        clean = image.copy()
        for box in boxes:
            x, y, w, h = box['bounds']
            cv.rectangle(clean, (x, y), (x+w, y+h), 255, 2)
        for a, b in runs:
            cv.line(clean, a, b, 255, 2)
        nodes.extend(labels(boxes, read_words(clean, image, language), width, height))
    if not nodes:
        raise ValueError('No blocks or text found. Use a light background with dark borders.')
    return dict(version=1, canvas=dict(width=width, height=height, dpi=96),
                nodes=nodes, edges=edges, paths=paths)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('image', type=Path)
    parser.add_argument('output', type=Path, help='New directory for diagram.json and optional exports')
    parser.add_argument('--language', default='en-US', help='Installed Windows OCR language')
    parser.add_argument('--no-ocr', action='store_true', help='Detect geometry only')
    parser.add_argument('--render', action='store_true', help='Also create Visio and PNG files')
    args = parser.parse_args()
    if args.output.exists():
        parser.error('Choose a new output directory.')
    with Image.open(args.image) as source:
        rgba = ImageOps.exif_transpose(source).convert('RGBA')
        gray = Image.new('L', rgba.size, 255)
        gray.paste(rgba.convert('L'), mask=rgba.getchannel('A'))
        model = parse(np.asarray(gray), None if args.no_ocr else args.language)
    args.output.mkdir(parents=True)
    path = args.output / 'diagram.json'
    path.write_text(json.dumps(model, ensure_ascii=False, indent=2), encoding='utf-8')
    print(f"Saved {path} ({len(model['nodes'])} nodes, {len(model['edges'])} connections). "
          'Review labels, arrow directions and junctions.')
    if args.render:
        subprocess.run(['pwsh', '-NoProfile', '-File', str(Path(__file__).with_name('visio_rebuild_scaffold.ps1')),
                        '-DiagramPath', str(path), '-VsdxPath', str(path.with_suffix('.vsdx')),
                        '-ExportFormats', 'png'], check=True)


if __name__ == '__main__':
    main()
