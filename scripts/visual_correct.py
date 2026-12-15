"""Refine a diagram using actual Visio renders. Requires numpy and Pillow."""

import argparse
import json
import shutil
import subprocess
import tempfile
from copy import deepcopy
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps


def load_image(path, size):
    with Image.open(path) as source:
        image = ImageOps.exif_transpose(source).convert('RGBA')
        if abs(image.width * size[1] / (image.height * size[0]) - 1) > 0.015:
            raise ValueError(f'{path} does not match the canvas aspect ratio. Check cropping.')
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
        if min(w, h) < 10:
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
        if (min(nx, ny) < 0 or nx + nw > width or ny + nh > height or
                2 * node.get('roundPx', 0) > min(nw / scale[0], nh / scale[1]) or
                not (0.7*w <= nw <= 1.3*w and 0.7*h <= nh <= 1.3*h) or
                any(intersects(shifted, np.array(other['bounds']) * scale)
                    for other in result['nodes'] if other is not node)):
            review.append(node['id'])
            continue
        if np.max(np.abs(shifted - bounds)) >= 1:
            node['bounds'] = (shifted / scale).round(3).tolist()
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
    subprocess.run(['pwsh', '-NoProfile', '-File', str(Path(__file__).with_name('visio_rebuild_scaffold.ps1')),
                    '-VsdxPath', str(folder / 'diagram.vsdx'), '-DiagramPath', str(model),
                    '-ExportFormats', 'png'], check=True, stdout=subprocess.DEVNULL)


def correct(model, source, output, rounds=3, radius=32, recolor=True):
    if output.exists():
        raise FileExistsError(f'Choose a new output directory: {output}')
    diagram = json.loads(model.read_text(encoding='utf-8-sig'))
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        best = Path(temp) / 'initial'
        render(diagram, best)
        canvas = diagram['canvas']
        ratio = min(1, 2048 / max(canvas['width'], canvas['height']))
        size = tuple(round(canvas[key] * ratio) for key in ('width', 'height'))
        if min(size) < 16:
            raise ValueError('Canvas too narrow for visual correction.')
        reference = load_image(source, size)
        preview = load_image(best / 'diagram.png', size)
        error = np.abs(preview - reference).mean(axis=2)
        report = {'initial_mae': float(error.mean()), 'comparison_size': size, 'rounds': []}
        for index in range(1, rounds + 1):
            if error.max() == 0:
                report['stop'] = 'pixel_match'
                break
            candidate, changes, review = propose(diagram, reference, preview, radius, recolor)
            record = {'changes': changes, 'review': review, 'accepted': False}
            report['rounds'].append(record)
            if not changes:
                report['stop'] = 'no_confident_changes'
                break
            trial = Path(temp) / str(index)
            render(candidate, trial)
            image = load_image(trial / 'diagram.png', size)
            delta = np.abs(image - reference).mean(axis=2)
            record['mae'] = float(delta.mean())
            # Compare identical regions around each modified node, including its old location.
            worse = []
            for change in changes:
                bounds = np.array(change['before']['bounds']) * ratio
                if region(delta, bounds, radius).mean() > region(error, bounds, radius).mean():
                    worse.append(change['id'])
            if worse or delta.mean() >= error.mean():
                report['stop'] = 'no_improvement'
                record['regressions'] = worse
                break
            record['accepted'] = True
            best, diagram, preview, error = trial, candidate, image, delta
        else:
            report['stop'] = 'round_limit'
        report['final_mae'] = float(error.mean())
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
    parser.add_argument('--keep-colors', action='store_true')
    args = parser.parse_args()
    if not 1 <= args.radius <= 128:
        parser.error('radius must be between 1 and 128')
    summary = correct(args.diagram, args.reference, args.output, args.rounds, args.radius, not args.keep_colors)
    print(f"RGB MAE {summary['initial_mae']:.5f} -> {summary['final_mae']:.5f} ({summary['stop']})")
