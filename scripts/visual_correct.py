"""Refine a diagram using actual Visio renders. Requires numpy and Pillow."""

import argparse
import json
import shutil
import subprocess

if __package__:
    from . import studio_tasks as tasks
else:
    import studio_tasks as tasks
import tempfile
from copy import deepcopy
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter, ImageOps


def comparison_size(reference, preview):
    """Use the reference resolution and preview aspect, independent of export DPI."""
    with Image.open(reference) as source:
        longest = min(2048, max(source.size))
    with Image.open(preview) as source:
        width, height = ImageOps.exif_transpose(source).size
    scale = longest/max(width, height)
    return round(width*scale), round(height*scale)


def load_image(path, size, aspect_mode='fit'):
    with Image.open(path) as source:
        image = ImageOps.exif_transpose(source).convert('RGBA')
        delta = abs(image.width * size[1] / (image.height * size[0]) - 1)
        if aspect_mode == 'strict' and delta > 0.015:
            raise ValueError(f'{path} does not match the canvas aspect ratio. Check cropping.')
        if aspect_mode == 'stretch':
            image = image.resize(size, Image.Resampling.LANCZOS)
        elif aspect_mode == 'fit':
            image = ImageOps.contain(image, size, Image.Resampling.LANCZOS)
            fitted = Image.new('RGBA', size, 'white')
            fitted.alpha_composite(image, ((size[0] - image.width) // 2,
                                           (size[1] - image.height) // 2))
            image = fitted
        elif aspect_mode != 'strict':
            raise ValueError(f'Unknown aspect mode: {aspect_mode}')
        white = Image.new('RGB', image.size, 'white')
        white.paste(image, mask=image.getchannel('A'))
        return np.asarray(white.resize(size, Image.Resampling.LANCZOS), dtype=np.float32)


def region(image, bounds, pad=0):
    x, y, w, h = bounds
    return image[max(0, round(y - pad)):round(y + h + pad),
                 max(0, round(x - pad)):round(x + w + pad)]


def gradients(rgb):
    gray = rgb.mean(axis=2)
    return np.hypot(*np.gradient(gray))


def edge_metrics(reference, preview):
    """Symmetric edge coverage with one comparison pixel of tolerance."""
    def edges(rgb):
        mask = gradients(rgb) >= 24
        nearby = Image.fromarray(mask.astype(np.uint8)).filter(ImageFilter.MaxFilter(3))
        return mask, np.asarray(nearby, dtype=bool)

    expected, near_expected = edges(reference)
    actual, near_actual = edges(preview)
    precision = float(near_expected[actual].mean()) if actual.any() else float(not expected.any())
    recall = float(near_actual[expected].mean()) if expected.any() else float(not actual.any())
    f1 = 2*precision*recall/(precision+recall) if precision+recall else 0.
    return dict(edge_precision=precision, edge_recall=recall, edge_f1=f1)


def quality(reference, preview, diagram=None):
    """Report pixel and structural agreement, plus the worst local mismatches."""
    reference, preview = (np.asarray(image, dtype=np.float32) for image in (reference, preview))
    error = np.abs(reference-preview).mean(axis=2)
    metrics = edge_metrics(reference, preview)
    mae = float(error.mean())
    score = 100*(.3*(1-mae/255) + .7*metrics['edge_f1'])
    result = dict(score=round(score, 3), mae=mae, **metrics)
    if diagram:
        h, w = error.shape
        scale = np.array([w/diagram['canvas']['width'], h/diagram['canvas']['height']]*2)
        regions = []
        for node in diagram['nodes']:
            if node.get('stroke') == node.get('fill') == 'none' and not node.get('text'):
                continue
            patch = region(error, np.array(node['bounds'])*scale, 2)
            if patch.size:
                regions.append(dict(id=node['id'], mae=float(patch.mean())))
        result['regions'] = sorted(regions, key=lambda r: -r['mae'])
    return result


def translation(reference, preview, bounds, radius):
    """Normalized cross-correlation of local edge maps, rejecting competing peaks."""
    x, y, w, h = map(round, bounds)
    left, top = max(0, x - radius), max(0, y - radius)
    window = reference[top:y + h + radius, left:x + w + radius]
    template = preview[y:y + h, x:x + w]
    if min(template.shape) < 8 or template.std() < 1:
        return None
    h, w = template.shape
    # Only valid placements are read, so circular wraparound cannot affect the score.
    centered = template - template.mean()
    spectrum = np.fft.rfft2(window) * np.fft.rfft2(centered, s=window.shape, axes=(0, 1)).conj()
    scores = np.fft.irfft2(spectrum, s=window.shape, axes=(0, 1))

    def sums(values):
        integral = np.pad(values.astype(np.float64), ((1, 0), (1, 0))).cumsum(0).cumsum(1)
        return integral[h:, w:] - integral[:-h, w:] - integral[h:, :-w] + integral[:-h, :-w]

    variance = sums(window ** 2) - sums(window) ** 2 / template.size
    scores = scores[:variance.shape[0], :variance.shape[1]] / np.sqrt(
        np.maximum(variance, 1) * np.sum(centered ** 2))
    row, col = np.unravel_index(scores.argmax(), scores.shape)
    peak = scores[row, col]
    scores[max(0, row - 3):row + 4, max(0, col - 3):col + 4] = -1
    if peak < 0.58 or peak - scores.max() < 0.06:
        return None
    return int(col + left - x), int(row + top - y)


def rectangle_bounds(image, bounds, radius):
    """Find four long straight sides. Ignore the center where labels tend to sit."""
    def sides(pixels, start, length, cross, span):
        margin = int(span * 0.16)
        strip = pixels[round(cross + margin):round(cross + span - margin)]
        if len(strip) < 8:
            return None
        positions = []
        for anchor in (start, start + length):
            lo = max(0, round(anchor) - radius - 1)
            delta = np.abs(np.diff(strip[:, lo:round(anchor) + radius + 2], axis=1)).max(axis=2)
            if not delta.size:
                return None
            strength = np.median(delta, axis=0)
            strong = np.flatnonzero(strength >= max(15, strength.max() * 0.38))
            if not strong.size or strong[-1] - strong[0] > 6:
                return None
            positions.append(float(lo + 1 + (strong[0] + strong[-1]) / 2))
        return positions

    x, y, w, h = bounds
    horizontal = sides(image, x, w, y, h)
    vertical = sides(image.transpose(1, 0, 2), y, h, x, w)
    if horizontal and vertical:
        l, r = horizontal
        t, b = vertical
        return [l, t, r - l, b - t]


def solid_fill(image, bounds):
    x, y, w, h = bounds
    inner = region(image, (x + 0.18*w, y + 0.18*h, 0.64*w, 0.64*h))
    if inner.size:
        color = np.median(inner, axis=(0, 1))
        if (np.abs(inner - color).max(axis=2) < 5).mean() > 0.7:
            return color


def intersects(a, b):
    return all(max(a[k], b[k]) < min(a[k] + a[k+2], b[k] + b[k+2]) for k in (0, 1))


def encloses(outer, inner):
    return all(outer[k] <= inner[k] and inner[k]+inner[k+2] <= outer[k]+outer[k+2]
               for k in (0, 1)) and any(outer[k] > inner[k] for k in (2, 3))


def safe_move(nodes, node, target):
    """Allow motion inside existing frames, preserving containment and sibling gaps."""
    for other in nodes:
        if other['id'] == node['id']:
            continue
        bounds = other['bounds']
        if other['type'] == 'rectangle' and encloses(bounds, node['bounds']):
            if not encloses(bounds, target):
                return False
        elif intersects(target, bounds):
            return False
    return True


def propose(diagram, reference, preview, radius, recolor):
    result = deepcopy(diagram)
    changes, review = [], []
    ref_edges, preview_edges = gradients(reference), gradients(preview)
    height, width = reference.shape[:2]
    scale = np.array([width / diagram['canvas']['width'], height / diagram['canvas']['height']] * 2)
    for node in result['nodes']:
        if node.get('locked'):
            continue
        old = deepcopy(node)
        bounds = np.array(node['bounds']) * scale
        x, y, w, h = bounds
        if min(w, h) < 10 or any(encloses(node['bounds'], other['bounds'])
                                for other in diagram['nodes'] if other['id'] != node['id']):
            review.append(node['id'])
            continue
        shifted = None
        if node['type'] == 'rectangle':
            before = rectangle_bounds(preview, bounds, min(6, radius))
            after = rectangle_bounds(reference, bounds, radius)
            if before and after:
                shifted = bounds + np.subtract(after, before)
        if shifted is None:
            shift = translation(ref_edges, preview_edges, bounds, radius)
            if shift is None:
                review.append(node['id'])
                continue
            shifted = bounds + [*shift, 0, 0]
        nx, ny, nw, nh = shifted
        target = (shifted / scale).round(3).tolist()
        if (min(nx, ny) < 0 or nx + nw > width or ny + nh > height or
                2 * node.get('roundPx', 0) > min(target[2:]) or
                not (0.7*w <= nw <= 1.3*w and 0.7*h <= nh <= 1.3*h) or
                not safe_move(diagram['nodes'], node, target) or
                not safe_move(result['nodes'], node, target)):
            review.append(node['id'])
            continue
        if np.max(np.abs(shifted - bounds)) >= 1:
            node['bounds'] = target
        if recolor and node['type'] != 'text' and node.get('fill') != 'none':
            color = solid_fill(reference, shifted)
            original = solid_fill(preview, bounds)
            if color is not None and original is not None and np.max(np.abs(color - original)) >= 6:
                node['fill'] = '#%02X%02X%02X' % tuple(color.round().astype(int))
        if node != old:
            changes.append({'id': node['id'], 'before': old, 'after': node})
    return result, changes, review


def render(diagram, folder):
    folder.mkdir()
    model = folder / 'diagram.json'
    model.write_text(json.dumps(diagram, ensure_ascii=False, indent=2), encoding='utf-8')
    tasks.run(['pwsh', '-NoProfile', '-File', str(Path(__file__).with_name('visio_rebuild_scaffold.ps1')),
                    '-VsdxPath', str(folder / 'diagram.vsdx'), '-DiagramPath', str(model),
                    '-ExportFormats', 'png'], check=True, stdout=subprocess.DEVNULL)


def change_window(change, scale):
    old, new = [np.array(change[key]['bounds']) * scale for key in ('before', 'after')]
    start = np.minimum(old[:2], new[:2]) - 2
    end = np.maximum(old[:2]+old[2:], new[:2]+new[2:]) + 2
    return [*start, *(end-start)]


def verify_changes(diagram, changes, reference, preview, error, temp, record):
    """Score each node locally, then render the survivor set and check global error."""
    h, w = error.shape
    scale = np.array([w / diagram['canvas']['width'], h / diagram['canvas']['height']] * 2)
    windows = {c['id']: change_window(c, scale) for c in changes}
    # Only share a render when no two edits use the same comparison pixels.
    batches = []
    for key, bounds in windows.items():
        for batch in batches:
            if not any(intersects(bounds, windows[other]) for other in batch):
                batch.append(key)
                break
        else:
            batches.append([key])
    pending = batches[::-1]
    accepted = []
    best = None
    trials = []
    current_score = quality(reference, preview)['score']
    while pending:
        ids = pending.pop()
        updates = {c['id']: c['after'] for c in changes if c['id'] in ids}
        candidate = dict(diagram, nodes=[updates.get(n['id'], n) for n in diagram['nodes']])
        folder = temp.with_name(f'round-{temp.name}-{len(trials)}')
        render(candidate, folder)
        image = load_image(folder / 'diagram.png', (w, h))
        delta = np.abs(image-reference).mean(axis=2)
        # Use tight windows around both positions so adjacent labels don't
        # dominate a node's score. Recheck previously accepted neighbors too.
        local_delta = {key: float(region(delta, windows[key]).mean() - region(error, windows[key]).mean())
                       for key in accepted + ids}
        worse = [key for key, diff in local_delta.items() if diff > 0]
        trials.append(dict(ids=ids, mae=float(delta.mean()), regressions=worse, local_delta=local_delta))
        survivors = [key for key in ids if local_delta[key] < 0]
        improves = not worse and len(survivors) == len(ids) and delta.mean() < error.mean()
        if improves:
            score = quality(reference, image)['score']
            trials[-1].update(score=score, score_regressed=score < current_score)
        if improves and score >= current_score:
            current_score = score
            accepted.extend(ids)
            best, diagram, preview, error = folder, candidate, image, delta
        elif survivors and len(survivors) < len(ids):
            pending.append(survivors)
        elif survivors and len(ids) > 1:
            # Split conflicting edits rather than abandoning all candidates.
            mid = len(ids)//2
            pending.extend([ids[mid:], ids[:mid]])
    record.update(trials=trials, accepted=bool(accepted), accepted_ids=accepted,
                  rejected_ids=[key for key in windows if key not in accepted], mae=float(error.mean()))
    return best, diagram, preview, error


def correct(model, source, output, rounds=3, radius=32, recolor=True, aspect_mode='fit'):
    if output.exists():
        raise FileExistsError(f'Choose a new output directory: {output}')
    diagram = json.loads(model.read_text(encoding='utf-8-sig'))
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        best = Path(temp) / 'initial'
        render(diagram, best)
        size = comparison_size(source, best / 'diagram.png')
        if min(size) < 16:
            raise ValueError('Canvas too narrow for visual correction.')
        reference = load_image(source, size, aspect_mode)
        preview = load_image(best / 'diagram.png', size)
        error = np.abs(preview - reference).mean(axis=2)
        report = {'initial_mae': float(error.mean()), 'comparison_size': size, 'rounds': []}
        report['initial_quality'] = quality(reference, preview, diagram)
        report['aspect_mode'] = aspect_mode
        for index in range(1, rounds + 1):
            if error.max() == 0:
                report['stop'] = 'pixel_match'
                break
            _, changes, review = propose(diagram, reference, preview, radius, recolor)
            record = {'changes': changes, 'review': review, 'accepted': False,
                      'accepted_ids': [], 'rejected_ids': []}
            report['rounds'].append(record)
            if not changes:
                report['stop'] = 'no_confident_changes'
                break
            trial, diagram, preview, error = verify_changes(
                diagram, changes, reference, preview, error, Path(temp) / str(index), record)
            if trial is None:
                report['stop'] = 'no_improvement'
                break
            best = trial
        else:
            report['stop'] = 'round_limit'
        report['final_mae'] = float(error.mean())
        report['final_quality'] = quality(reference, preview, diagram)
        report['score_change'] = round(report['final_quality']['score'] -
                                       report['initial_quality']['score'], 3)
        delivery = Path(temp) / 'result'
        shutil.copytree(best, delivery)
        shutil.copyfile(Path(temp) / 'initial' / 'diagram.png', delivery / 'before.png')
        Image.fromarray(np.clip(error * 4, 0, 255).astype('uint8')).save(delivery / 'difference.png')
        (delivery / 'report.json').write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
        delivery.rename(output)
        return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('diagram', type=Path)
    parser.add_argument('reference', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--rounds', type=int, default=3, choices=range(1, 11))
    parser.add_argument('--radius', type=int, default=32, help='Local search radius in comparison pixels')
    parser.add_argument('--aspect-mode', choices=('fit', 'strict', 'stretch'), default='fit',
                        help='Fit the reference with white margins, enforce the old 1.5%% limit, or stretch')
    parser.add_argument('--keep-colors', action='store_true')
    args = parser.parse_args()
    if not 1 <= args.radius <= 128:
        parser.error('radius must be between 1 and 128')
    summary = correct(args.diagram, args.reference, args.output, args.rounds, args.radius,
                      not args.keep_colors, args.aspect_mode)
    print(f"Visual score {summary['initial_quality']['score']} -> {summary['final_quality']['score']}")
    print(f"RGB MAE {summary['initial_mae']:.5f} -> {summary['final_mae']:.5f} ({summary['stop']})")
