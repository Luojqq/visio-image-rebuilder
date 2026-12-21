"""Convert a block diagram to editable Visio JSON locally."""

import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import subprocess
import tempfile

import cv2 as cv
import numpy as np
from PIL import Image, ImageOps

try:
    from .vision_review import review_image
except ImportError:
    from vision_review import review_image

INK = '#242021'
PEN = dict(stroke=INK, linePt=0.72)


def working_image(gray):
    """Estimate text scale on a bounded image before looking for line segments."""
    height, width = gray.shape
    longest = max(gray.shape)
    scale = min(1, 2048 / longest)
    sample = gray if scale == 1 else cv.resize(
        gray, (max(2, round(width*scale)), max(2, round(height*scale))), interpolation=cv.INTER_AREA)
    sizes = cv.connectedComponentsWithStats((sample < 192).astype(np.uint8))[2][1:]
    glyphs = sizes[(sizes[:, 4] > 3) & (sizes[:, 3] > 2) & (sizes[:, 3] < max(sample.shape)*.08), 3]
    if len(glyphs) >= 80:
        typical = np.median(glyphs) / scale
        if typical < 7 or typical > 9:
            # Bound the adjustment for sparse lettering and very dense pages.
            scale = min(2048 / longest, np.clip(1024 / longest, 6 / typical, 11 / typical))
            scale = min(2.1, float(scale))
    elif len(glyphs) >= 6 and np.median(glyphs) > 40:
        scale *= 32 / np.median(glyphs)
    if scale == 1:
        return gray
    return cv.resize(gray, (max(2, round(width*scale)), max(2, round(height*scale))),
                     interpolation=cv.INTER_CUBIC)


def suppress_lettering(mask):
    """Remove groups of large, closely spaced glyphs from geometry only."""
    _, labels, stats, _ = cv.connectedComponentsWithStats(mask)
    candidates = [(x, y, w, h, i) for i, (x, y, w, h, area) in enumerate(stats[1:], 1)
                  if 17 <= h <= max(mask.shape)*.08 and w <= 1.2*h and area >= .08*w*h]
    if len(candidates) < 3:
        return
    # Avoid erasing rows of small closed flowchart nodes.
    closed = set()
    for contour in cv.findContours(mask, cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE)[0]:
        x, y = contour[0, 0]
        i = labels[y, x]
        w, h = stats[i, 2:4]
        if w >= 26 and h >= 18 and cv.contourArea(contour, oriented=True) > .35*w*h:
            closed.add(i)
    remove = set()
    active = []
    for x, y, w, h, i in sorted(candidates):
        active = [prev for prev in active if prev[0] + .6*prev[2] >= x]
        group = next((g for right, top, height, g in reversed(active)
                      if right <= x+2 and abs(y-top) <= .2*h and abs(height-h) <= .25*h), [])
        group.append(i)
        if len(group) >= 3 and not closed.issuperset(group[-3:]):
            remove.update(group[-3:])
        active.append((x+w, y, h, group))
    if remove:
        mask[np.isin(labels, list(remove))] = 0


def restore_units(model, width, height):
    canvas = model['canvas']
    sx, sy = width / canvas['width'], height / canvas['height']
    if sx == sy == 1:
        return model
    canvas.update(width=width, height=height)
    for node in model['nodes']:
        x, y, w, h = node['bounds']
        node['bounds'] = [x*sx, y*sy, min(w*sx, width-x*sx), min(h*sy, height-y*sy)]
        if 'roundPx' in node:
            node['roundPx'] *= min(sx, sy)
        for prop in ('fontSize', 'lineSpacingPt'):
            if prop in node:
                node[prop] = max(1, min(512, node[prop]*sy))
    for obj in model['nodes'] + model['edges'] + model['paths']:
        if 'linePt' in obj:
            obj['linePt'] = min(512, obj['linePt']*min(sx, sy))
        for prop in ('via', 'points'):
            if prop in obj:
                obj[prop] = [(x*sx, y*sy) for x, y in obj[prop]]
    return model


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


def blocks(mask, lines, rgb):
    boxes = []

    def add(x, y, w, h, kind='rectangle', **attrs):
        bounds = [x, y, w, h]
        # Compare physical sides: thick outlines shift the two sides in opposite directions.
        for box in boxes:
            a, b, c, d = box['bounds']
            if max(abs(x-a), abs(y-b), abs(x+w-a-c), abs(y+h-b-d)) <= 4:
                return
        fill = 'none'
        if rgb is not None:
            # A central sample avoids strokes and the corners of diamonds.
            area = rgb[y+h//3:y+2*h//3, x+w//4:x+3*w//4]
            color = np.median(area, axis=(0, 1))
            if color.min() < 248 and (np.abs(area-color).max(axis=2) <= 6).mean() > .55:
                fill = '#%02X%02X%02X' % tuple(color.round().astype(int))
        boxes.append(dict(type=kind, bounds=bounds, fill=fill, **PEN, **attrs))

    # Inner contours survive even when external arrows touch a border.
    for c in cv.findContours(mask, cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE)[0]:
        x, y, w, h = cv.boundingRect(c)
        if w < 26 or h < 18:
            continue
        ratio = cv.contourArea(c, oriented=True) / (w*h)
        if ratio < .87:
            if .41 <= ratio <= .56:
                vertices = cv.approxPolyDP(c, .03*cv.arcLength(c, True), True)
                expected = [(x+w/2, y), (x+w, y+h/2), (x+w/2, y+h), (x, y+h/2)]
                if len(vertices) == 4 and all(
                        np.min(np.linalg.norm((vertices[:, 0]-pt)/[w, h], axis=1)) < .1
                        for pt in expected):
                    add(x, y, w-1, h-1, 'diamond')
            elif .69 <= ratio <= .83 and len(c) >= 8:
                normalized = 2*(c[:, 0] - [x, y])/[w-1, h-1] - 1
                if np.mean(np.abs(np.linalg.norm(normalized, axis=1)-1)) < .05:
                    add(x, y, w-1, h-1, 'ellipse')
            continue
        corner = min(8, w//5, h//5)
        dx, dy = c[:, 0, 0] - x, c[:, 0, 1] - y
        insets = [np.min(i+j) for i in (dx, w-1-dx) for j in (dy, h-1-dy)]
        rounded = np.mean(insets) > 3 or min(insets) >= 3
        add(x, y, w-1, h-1, **({'roundPx': corner} if rounded else {}))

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
            if box['type'] != 'rectangle':
                continue
            if axis:
                x, y, w, h = y, x, h, w
            if min(abs(pos-y), abs(pos-y-h)) <= 3 and start >= x-6 and end <= x+w+6:
                break
        else:
            yield ((pos, start), (pos, end)) if axis else ((start, pos), (end, pos))


def marked_crossing(mask, x, y):
    """Look for a solid junction dot wider than both intersecting strokes."""
    if mask is None or min(x, y, mask.shape[1]-1-x, mask.shape[0]-1-y) < 7:
        return False
    patch = mask[y-7:y+8, x-7:x+8] != 0
    arms = [patch[i, 3:12].sum() for i in (0, 14)] + [patch[3:12, i].sum() for i in (0, 14)]
    if not min(arms) or max(arms) > 4:
        return False
    offset = max(2, max(arms)//2 + 1)
    return all(patch[7+i, 7+j] for i in (-offset, offset) for j in (-offset, offset))


def routes(runs, mask=None):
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
            joint = (p[0], coord) if axis else (coord, p[1])
            # Snap both runs to the same intersection, even when the short
            # leg of a T stops a pixel before reaching the long one.
            if (min(abs(pt[cross]-p[cross]) for pt in (a, b)) > 2 and
                    min(abs(pt[axis]-coord) for pt in (p, q)) > 2 and
                    not marked_crossing(mask, *joint)):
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
    if x != other[0] and y != other[1]:
        dx, dy = np.subtract(other, tip)
        length = np.hypot(dx, dy)
        u, v = dx/length, dy/length
        strip = cv.warpAffine(mask, np.array([[u, -v, x+6*v], [v, u, y-6*u]]),
                              (24, 13), flags=cv.WARP_INVERSE_MAP | cv.INTER_NEAREST)
        # Compare the head with the shaft, ignoring the adjacent node border.
        widths = np.count_nonzero(strip, axis=0)
        shaft = np.median(widths[14:21])
        return np.count_nonzero(widths[5:13] >= max(5, shaft+3)) >= 2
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


def anchor(box, point, other, tolerance=5):
    x, y, w, h = box['bounds']
    px, py = point
    ax, ay = (px-x)/w, (py-y)/h
    if box['type'] == 'rectangle':
        horizontal, vertical = py == other[1], px == other[0]
        if not (x-tolerance <= px <= x+w+tolerance and y-tolerance <= py <= y+h+tolerance):
            return
        dx, dy = min(abs(px-x), abs(px-x-w)), min(abs(py-y), abs(py-y-h))
        if horizontal or (not vertical and dx < dy):
            ax = round(ax)
        else:
            ay = round(ay)
    else:
        u, v = 2*ax-1, 2*ay-1
        length = np.hypot(u, v) if box['type'] == 'ellipse' else abs(u)+abs(v)
        if not length:
            return
        ax, ay = (1+u/length)/2, (1+v/length)/2
    a, b = [float(min(1, max(0, t))) for t in (ax, ay)]
    distance = np.hypot(x+a*w-px, y+b*h-py)
    if distance <= tolerance:
        return distance, w*h, box['id'], [a, b]


def nearest(boxes, point, other, tolerance=5):
    return min((hit for b in boxes if (hit := anchor(b, point, other, tolerance))), default=None)


def connections(mask, boxes, runs, extra):
    height, width = mask.shape
    edges, paths, taps = [], [], {}

    def attach(point, other):
        px, py = point
        match = nearest(boxes, point, other) if degree[point] == 1 else None
        if match:
            return match[2:]
        if point not in taps:
            x = max(0, min(px-1, width-2))
            y = max(0, min(py-1, height-2))
            taps[point] = dict(id=f'tap{len(taps)+1}', type='rectangle', bounds=[x, y, 2, 2],
                               fill='none', stroke='none', locked=True)
            if degree[point] == 4 and marked_crossing(mask, px, py):
                taps[point].update(type='ellipse', bounds=[px-3, py-3, 6, 6], fill=INK)
        x, y, w, h = taps[point]['bounds']
        return taps[point]['id'], [(px-x)/w, (py-y)/h]

    chains = list(routes(runs, mask))
    degree = Counter(pt for path in chains for pt in (path[0], path[-1]))
    for path in chains:
        start, a = attach(path[0], path[1])
        end, b = attach(path[-1], path[-2])
        # Detached short strokes usually belong to letters or small symbols.
        if (path[0] in taps and path[-1] in taps and degree[path[0]] == degree[path[-1]] == 1
                and len(path) == 2 and max(abs(x-y) for x, y in zip(*path)) < 64):
            continue
        pen = dict(**PEN, beginArrow=4 if degree[path[0]] == 1 and has_arrow(mask, path[0], path[1]) else 0,
                   arrow=4 if degree[path[-1]] == 1 and has_arrow(mask, path[-1], path[-2]) else 0)
        if start == end:
            paths.append(dict(points=path, **pen))
        else:
            edges.append({'from': start, 'fromAnchor': a, 'to': end, 'toAnchor': b,
                          'via': path[1:-1], **pen})
    for p, q, dashed in extra:
        a, b = nearest(boxes, p, q, 10), nearest(boxes, q, p, 10)
        if a and b and a[2] != b[2]:
            edges.append({'from': a[2], 'fromAnchor': a[3], 'to': b[2], 'toAnchor': b[3],
                          'dash': 2 if dashed else 1, 'beginArrow': 4 if has_arrow(mask, p, q) else 0,
                          'arrow': 4 if has_arrow(mask, q, p) else 0, **PEN})
        elif dashed:
            paths.append(dict(points=[p, q], dash=2, **PEN))
    active = {edge[k] for edge in edges for k in ('from', 'to')}
    return [tap for tap in taps.values() if tap['id'] in active], edges, paths


def dividers(mask, boxes):
    for a, b in wires(strokes(mask, 9, 41), boxes):
        plane, (x, y), (end, _) = (mask.T, a[::-1], b[::-1]) if a[0] == b[0] else (mask, a, b)
        strip = plane[y, x:end+1]
        margin = plane[max(0, y-4):y+5, x:end+1]
        if np.count_nonzero(margin) > 4*np.count_nonzero(strip):
            continue
        changes = np.flatnonzero(np.diff(strip > 0))
        if len(changes) >= 8:
            # A dashed rule has regular intervals. Letters do not.
            intervals = np.diff(changes[::2])
            period = np.median(intervals)
            if period >= 5 and np.mean(np.abs(intervals-period) <= 1) > 0.8:
                yield a, b, True


def straight_segments(mask):
    # A thin staircase can fragment in the Hough transform. Fit each isolated
    # stroke first, discarding contours that spread too far from a straight line.
    for c in cv.findContours(mask, cv.RETR_EXTERNAL, cv.CHAIN_APPROX_NONE)[0]:
        _, _, w, h = cv.boundingRect(c)
        if min(w, h) < 5 or max(w, h) < 22:
            continue
        dx, dy, x, y = cv.fitLine(c, cv.DIST_L2, 0, .01, .01).flatten()
        points = c[:, 0] - [x, y]
        if np.percentile(np.abs(points @ [-dy, dx]), 90) > 3:
            continue
        along = points @ [dx, dy]
        ends = [np.array([x, y]) + t*np.array([dx, dy]) for t in (along.min(), along.max())]
        yield np.rint(ends).astype(int).flatten().tolist()
    # Crossings can connect otherwise independent strokes into a single contour.
    segments = cv.HoughLinesP(mask, 1, np.pi/360, 18, minLineLength=22, maxLineGap=3)
    if segments is not None:
        yield from segments[:, 0].tolist()


def diagonals(mask, boxes, runs):
    # Fit a shaft only when it meets two distinct node outlines.
    if len(boxes) < 2:
        return
    isolated = mask.copy()
    for box in boxes:
        x, y, w, h = box['bounds']
        if not any(b is not box and contains(box['bounds'], *b['bounds'][:2]) and
                               contains(box['bounds'], b['bounds'][0]+b['bounds'][2],
                                        b['bounds'][1]+b['bounds'][3]) for b in boxes):
            cv.rectangle(isolated, (x-1, y-1), (x+w+1, y+h+1), 0, -1)
    for a, b in runs:
        cv.line(isolated, a, b, 0, 3)
    accepted = []
    for line in sorted(straight_segments(isolated), key=lambda r: -np.hypot(r[0]-r[2], r[1]-r[3])):
        x, y, u, v = line
        if min(abs(x-u), abs(y-v)) < 5:
            continue
        a, b = (x, y), (u, v)
        if any(max(abs(a-b) for a, b in zip(line, other)) <= 10 for other in accepted):
            continue
        start, end = nearest(boxes, a, b, 10), nearest(boxes, b, a, 10)
        if start and end and start[2] != end[2]:
            accepted.append(line)
            yield a, b, False


def trace_symbols(mask, gray, taps, edges):
    """Trace compact line art next to an open wire end as editable contours."""
    degree = Counter(e[key] for e in edges for key in ('from', 'to'))
    tips = [n['bounds'][:2] for n in taps if degree[n['id']] == 1]
    if not tips:
        return
    _, components, stats, _ = cv.connectedComponentsWithStats(mask)
    for index, (x, y, w, h, area) in enumerate(stats[1:], 1):
        if not (12 <= min(w, h) and 20 <= max(w, h) <= 64 and .08 < area/(w*h) < .75):
            continue
        if not any(x-12 <= px <= x+w+12 and y-12 <= py <= y+h+12 for px, py in tips):
            continue
        patch = (components[y:y+h, x:x+w] == index).astype(np.uint8)
        # Separate nearby arcs joined by light antialiasing pixels.
        dense = patch & (gray[y:y+h, x:x+w] < 160)
        if dense.sum() > area * .5:
            patch = dense
        contours = cv.findContours(patch, cv.RETR_LIST, cv.CHAIN_APPROX_SIMPLE)[0]
        for c in contours:
            if cv.arcLength(c, True) >= 8:
                points = (cv.approxPolyDP(c, .45, True)[:, 0] + [x, y]).tolist()
                if len(points) >= 3:
                    yield dict(points=points + [points[0]], stroke=INK, linePt=.44)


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


def label_owner(boxes, bounds):
    """Use word overlap and the actual shape, including curved and sloped sides."""
    x, y, w, h = bounds
    if min(w, h) <= 0:
        return None
    candidates = []
    for box in boxes:
        a, b, c, d = box['bounds']
        dx, dy = abs((2*x+w-2*a)/c-1), abs((2*y+h-2*b)/d-1)
        if box['type'] == 'diamond' and dx+dy > 1:
            continue
        if box['type'] == 'ellipse' and dx*dx+dy*dy > 1:
            continue
        overlap = max(0, min(x+w, a+c)-max(x, a))*max(0, min(y+h, b+d)-max(y, b))
        if overlap >= .65*w*h:
            candidates.append((c*d, -overlap, dx+dy, box['id']))
    return min(candidates)[-1] if candidates else None


def labels(boxes, words, width, height):
    groups = defaultdict(list)
    for word, (x, y, w, h) in words:
        word = word.strip()
        if not word or not (any(ch.isalnum() for ch in word) or word in '+−-=±×÷∑∫√∞∂∇≤≥→'):
            continue
        parent = label_owner(boxes, (x, y, w, h))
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
                               contains(box['bounds'], *b['bounds'][:2]) and
                               contains(box['bounds'], b['bounds'][0]+b['bounds'][2],
                                        b['bounds'][1]+b['bounds'][3]) for b in boxes)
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


def erase_outline(image, box, color):
    x, y, w, h = box['bounds']
    if box['type'] == 'ellipse':
        cv.ellipse(image, (x+w//2, y+h//2), (w//2, h//2), 0, 0, 360, color, 4)
    elif box['type'] == 'diamond':
        vertices = [(x+w//2, y), (x+w, y+h//2), (x+w//2, y+h), (x, y+h//2)]
        cv.polylines(image, [np.array(vertices, np.int32)], True, color, 4)
    else:
        cv.rectangle(image, (x, y), (x+w, y+h), color, 2)


def parse(image, language='en-US'):
    rgb = image if image.ndim == 3 else None
    if rgb is not None:
        image = cv.cvtColor(rgb, cv.COLOR_RGB2GRAY)
    original_h, original_w = image.shape
    if min(original_h, original_w) < 2:
        raise ValueError('Image too narrow for diagram detection.')
    # Normalize dark pages and faint scans without clipping regular artwork.
    sample = image[::max(1, original_h//512), ::max(1, original_w//512)]
    if np.median(sample) < 96:
        image = 255-image
        rgb = None if rgb is None else 255-rgb
        sample = 255-sample
    low, high = np.percentile(sample, [.5, 90])
    if low >= 170 and high-low >= 16:
        image = np.clip((image.astype(np.float32)-low)*(255/(high-low)), 0, 255).astype(np.uint8)
    image = working_image(image)
    height, width = image.shape
    # Thin antialiased strokes lose contrast after downsampling.
    threshold = 192 + round(5 * max(0, width/original_w - 1))
    mask = (image < threshold).astype(np.uint8)*255
    if rgb is None and np.median(sample) < 192:
        local = cv.morphologyEx(image, cv.MORPH_CLOSE, np.ones((9, 9), np.uint8))
        mask[cv.subtract(local, image) < 20] = 0
    if rgb is not None:
        if rgb.shape[:2] != image.shape:
            rgb = cv.resize(rgb, (width, height), interpolation=cv.INTER_CUBIC)
        # Keep uniform colored interiors clear of the outline detector.
        background = cv.morphologyEx(image, cv.MORPH_CLOSE, np.ones((7, 7), np.uint8))
        interior = (image >= 64) | (rgb.max(axis=2)-rgb.min(axis=2) > 32)
        mask[(cv.subtract(background, image) < 25) & interior] = 0
    suppress_lettering(mask)
    lines = list(strokes(mask))
    boxes = blocks(mask, lines, rgb)
    # Retry tiny schematics at double resolution only if no node survived.
    if not boxes and max(width, height) <= 512 and np.any(mask):
        image = cv.resize(image, None, fx=2, fy=2, interpolation=cv.INTER_CUBIC)
        mask = cv.resize(mask, None, fx=2, fy=2, interpolation=cv.INTER_NEAREST)
        height, width = image.shape
        if rgb is not None:
            rgb = cv.resize(rgb, (width, height))
        lines = list(strokes(mask))
        boxes = blocks(mask, lines, rgb)
    wire_mask = mask.copy()
    for box in boxes:
        if box['type'] != 'rectangle':
            erase_outline(wire_mask, box, 0)
    runs = list(wires(strokes(wire_mask), boxes))
    extra = list(dividers(wire_mask, boxes)) + list(diagonals(wire_mask, boxes, runs))
    taps, edges, paths = connections(mask, boxes, runs, extra)
    paths.extend(trace_symbols(mask, image, taps, edges))
    nodes = boxes + taps
    if language:
        clean = image.copy()
        for box in boxes:
            erase_outline(clean, box, 255)
        for a, b in runs:
            cv.line(clean, a, b, 255, 2)
        for a, b, _ in extra:
            cv.line(clean, a, b, 255, 2)
        nodes.extend(labels(boxes, read_words(clean, image, language), width, height))
    if not nodes:
        raise ValueError('No blocks or text found. Use a light background with dark borders.')
    model = dict(version=1, canvas=dict(width=width, height=height, dpi=96),
                 nodes=nodes, edges=edges, paths=paths)
    return restore_units(model, original_w, original_h)


def review_report(model, source, language):
    """List recognition decisions that need human semantic verification."""
    labels = [{'node': node['id'], 'text': node.get('text', ''),
               'status': 'needs_manual_review'}
              for node in model['nodes'] if node.get('text')]
    edges = [{'index': index, 'from': edge['from'], 'to': edge['to'],
              'beginArrow': edge.get('beginArrow', 0), 'arrow': edge.get('arrow', 0),
              'status': 'needs_manual_review'}
             for index, edge in enumerate(model['edges'], 1)]
    icons = [{'path': index, 'status': 'contour_only', 'meaning': None}
             for index, _ in enumerate(model.get('paths', []), 1)]
    return {
        'source': str(source),
        'ocr': {'engine': 'Windows OCR' if language else None,
                'language': language, 'labels': labels},
        'connectivity': edges,
        'traced_paths': icons,
        'notice': 'Geometry checks do not validate OCR text, arrow direction, junction semantics, or icon meaning.'
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('image', type=Path)
    parser.add_argument('output', type=Path, help='New directory for diagram.json and optional exports')
    parser.add_argument('--language', default='en-US', help='Installed Windows OCR language')
    parser.add_argument('--no-ocr', action='store_true', help='Detect geometry only')
    parser.add_argument('--vision-review', action='store_true',
                        help='Upload the source image for optional multimodal semantic review')
    parser.add_argument('--vision-model', default='gpt-4o-mini', help='Model for --vision-review')
    parser.add_argument('--render', action='store_true', help='Also create Visio and PNG files')
    args = parser.parse_args()
    if args.output.exists():
        parser.error('Choose a new output directory.')
    with Image.open(args.image) as source:
        rgba = ImageOps.exif_transpose(source).convert('RGBA')
        rgb = Image.new('RGB', rgba.size, 'white')
        rgb.paste(rgba, mask=rgba.getchannel('A'))
        model = parse(np.asarray(rgb), None if args.no_ocr else args.language)
    args.output.mkdir(parents=True)
    path = args.output / 'diagram.json'
    path.write_text(json.dumps(model, ensure_ascii=False, indent=2), encoding='utf-8')
    review_path = args.output / 'review.json'
    report = review_report(model, args.image, None if args.no_ocr else args.language)
    if args.vision_review:
        report['online_review'] = review_image(args.image, args.vision_model)
    review_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    print(f"Saved {path} ({len(model['nodes'])} nodes, {len(model['edges'])} connections). "
          f'Review checklist saved to {review_path}.')
    if args.render:
        subprocess.run(['pwsh', '-NoProfile', '-File', str(Path(__file__).with_name('visio_rebuild_scaffold.ps1')),
                        '-DiagramPath', str(path), '-VsdxPath', str(path.with_suffix('.vsdx')),
                        '-ExportFormats', 'png'], check=True)
        if __package__:
            from .visual_score import compare
        else:
            from visual_score import compare
        metrics = compare(args.image, path.with_suffix('.png'))
        report['visual_quality'] = metrics
        review_path.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
        print(f"Visual score {metrics['score']}/100, edge F1 {metrics['edge_f1']:.4f}")


if __name__ == '__main__':
    main()
