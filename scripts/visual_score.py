"""Compare references, reconstructions and semantic diagram models locally."""

import argparse
from collections import Counter
from difflib import SequenceMatcher
import json
from pathlib import Path
import re

import cv2 as cv
import numpy as np

if __package__:
    from .science_symbols import latex_to_unicode
    from .visual_correct import comparison_size, load_image, quality
else:
    from science_symbols import latex_to_unicode
    from visual_correct import comparison_size, load_image, quality

DEFAULT_WEIGHTS = {
    'shape_accuracy': 0.20,
    'text_accuracy': 0.20,
    'connection_accuracy': 0.25,
    'arrow_accuracy': 0.15,
    'layout_fidelity': 0.10,
    'style_fidelity': 0.10,
}


def _node_point(node, anchor=None):
    x, y, w, h = node['bounds']
    ax, ay = anchor if anchor is not None else (0.5, 0.5)
    return float(x + w * ax), float(y + h * ay)


def _tip_has_arrow(mask, tip, other):
    """Detect a triangular arrowhead widening along the shaft near `tip`."""
    h, w = mask.shape
    tx, ty = float(tip[0]), float(tip[1])
    ox, oy = float(other[0]), float(other[1])
    dx, dy = ox - tx, oy - ty
    length = float(np.hypot(dx, dy))
    if length < 12:
        return False
    u, v = dx / length, dy / length
    span = min(28, max(16, int(length * 0.45)))
    # Sample perpendicular strips along the shaft starting just off the node border.
    matrix = np.array([[u, -v, tx + 7 * v], [v, u, ty - 7 * u]], dtype=np.float32)
    strip = cv.warpAffine(mask, matrix, (span, 15), flags=cv.WARP_INVERSE_MAP | cv.INTER_NEAREST)
    widths = np.count_nonzero(strip, axis=0)
    shaft = float(np.median(widths[min(14, span - 4):])) if span >= 16 else float(np.median(widths[-5:]))
    head = widths[2:min(13, span - 3)]
    if not len(head):
        return False
    return bool(np.count_nonzero(head >= max(5, shaft + 2.5)) >= 2 and int(head.max()) >= max(5, shaft + 3))


def check_arrows(reference, model, aspect_mode='fit'):
    """Verify directed edge arrow polarity against the source raster image."""
    canvas = model.get('canvas', {})
    width = int(round(canvas.get('width', 0)))
    height = int(round(canvas.get('height', 0)))
    if width < 2 or height < 2:
        return dict(checked=0, matched=0, reversed=[], arrow_consistency=1.0)
    rgb = load_image(reference, (width, height), aspect_mode).astype(np.uint8)
    gray = cv.cvtColor(rgb, cv.COLOR_RGB2GRAY)
    if np.median(gray) < 96:
        gray = 255 - gray
    mask = (gray < 192).astype(np.uint8) * 255
    nodes = {n['id']: n for n in model.get('nodes', [])}
    checked = 0
    matched = 0
    reversed_edges = []
    for index, edge in enumerate(model.get('edges', [])):
        src = nodes.get(edge.get('from'))
        dst = nodes.get(edge.get('to'))
        if not src or not dst or edge.get('from') == edge.get('to'):
            continue
        end_pred = bool(edge.get('arrow', 5))
        begin_pred = bool(edge.get('beginArrow', 0))
        if end_pred == begin_pred:
            continue
        via = edge.get('via') or []
        p_start = _node_point(src, edge.get('fromAnchor'))
        p_end = _node_point(dst, edge.get('toAnchor'))
        next_start = tuple(via[0]) if via else p_end
        prev_end = tuple(via[-1]) if via else p_start
        if np.hypot(p_start[0] - next_start[0], p_start[1] - next_start[1]) < 14:
            continue
        if np.hypot(p_end[0] - prev_end[0], p_end[1] - prev_end[1]) < 14:
            continue
        begin_seen = _tip_has_arrow(mask, p_start, next_start)
        end_seen = _tip_has_arrow(mask, p_end, prev_end)
        if begin_seen == end_seen:
            continue
        checked += 1
        if (begin_seen == begin_pred) and (end_seen == end_pred):
            matched += 1
        else:
            reversed_edges.append(index)
    consistency = round(matched / checked, 4) if checked else 1.0
    return dict(
        checked=checked,
        matched=matched,
        reversed=reversed_edges,
        arrow_consistency=consistency,
    )


def _iou(a, b):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    x1, y1 = max(ax, bx), max(ay, by)
    x2, y2 = min(ax + aw, bx + bw), min(ay + ah, by + bh)
    inter = max(0.0, x2 - x1) * max(0.0, y2 - y1)
    union = aw * ah + bw * bh - inter
    return inter / union if union > 0 else 0.0


def _is_tap(node):
    w, h = node['bounds'][2:4]
    return node.get('stroke') == 'none' and node.get('fill') == 'none' and max(w, h) <= 4 and not node.get('text')


def _norm_text(node):
    text = node.get('text') or ''
    if not text and node.get('latex'):
        text = latex_to_unicode(node['latex'])
    return re.sub(r'\s+', ' ', text).strip()


def _parse_hex(color):
    if not color or color == 'none':
        return None
    if isinstance(color, str) and re.fullmatch(r'#[0-9A-Fa-f]{6}', color):
        return tuple(int(color[i:i + 2], 16) for i in (1, 3, 5))
    return None


def _color_match(a, b):
    ca, cb = _parse_hex(a), _parse_hex(b)
    if ca is None and cb is None:
        return 1.0
    if ca is None or cb is None:
        return 0.0
    dist = max(abs(x - y) for x, y in zip(ca, cb))
    return max(0.0, 1.0 - dist / 64.0) if dist > 16 else 1.0


def _scaled_nodes(model):
    """Return non-tap nodes normalized into [0, 1] canvas coordinates."""
    canvas = model.get('canvas', {})
    w = float(canvas.get('width', 1) or 1)
    h = float(canvas.get('height', 1) or 1)
    out = []
    for n in model.get('nodes', []):
        if _is_tap(n):
            continue
        x, y, bw, bh = n['bounds']
        out.append((n, [x / w, y / h, bw / w, bh / h]))
    return out


def _edge_polarity(edge):
    return bool(edge.get('beginArrow', 0)), bool(edge.get('arrow', 5))


def _canonical_edges(model, id_map):
    """Map edges to canonical (u, v, arrow_at_u, arrow_at_v) tuples over matched IDs."""
    records = []
    for index, edge in enumerate(model.get('edges', [])):
        u = id_map.get(edge.get('from'))
        v = id_map.get(edge.get('to'))
        if not u or not v:
            continue
        b_arr, e_arr = _edge_polarity(edge)
        if u <= v:
            records.append((u, v, b_arr, e_arr, index))
        else:
            records.append((v, u, e_arr, b_arr, index))
    return records


def evaluate_models(predicted, reference, weights=None):
    """Evaluate a reconstructed model against a ground-truth model across 6 dimensions."""
    w_map = dict(DEFAULT_WEIGHTS)
    if weights:
        w_map.update(weights)
    total_w = sum(w_map.values())
    w_map = {k: v / total_w for k, v in w_map.items()}

    pred_nodes = _scaled_nodes(predicted)
    ref_nodes = _scaled_nodes(reference)

    # Greedy optimal IoU matching (with center proximity tie-breaker).
    candidates = []
    for pi, (pn, pb) in enumerate(pred_nodes):
        for ri, (rn, rb) in enumerate(ref_nodes):
            iou = _iou(pb, rb)
            cx_p, cy_p = pb[0] + pb[2] / 2, pb[1] + pb[3] / 2
            cx_r, cy_r = rb[0] + rb[2] / 2, rb[1] + rb[3] / 2
            dist = float(np.hypot(cx_p - cx_r, cy_p - cy_r))
            if iou >= 0.2 or dist <= 0.06:
                candidates.append((iou, -dist, pi, ri))
    candidates.sort(reverse=True)
    used_p, used_r = set(), set()
    matches = []
    for iou, _, pi, ri in candidates:
        if pi in used_p or ri in used_r:
            continue
        used_p.add(pi)
        used_r.add(ri)
        matches.append((pred_nodes[pi][0], ref_nodes[ri][0], iou))

    # 1. Shape accuracy (20%): node detection F1 * shape type agreement.
    n_pred, n_ref = len(pred_nodes), len(ref_nodes)
    if n_pred == 0 and n_ref == 0:
        node_f1 = 1.0
        shape_accuracy = 1.0
    elif not matches:
        node_f1 = 0.0
        shape_accuracy = 0.0
    else:
        node_f1 = 2 * len(matches) / (n_pred + n_ref)
        type_agree = sum(1 for pn, rn, _ in matches if pn.get('type') == rn.get('type')) / len(matches)
        shape_accuracy = node_f1 * type_agree

    # 2. Text accuracy (20%): normalized text/LaTeX similarity across all labeled nodes.
    text_scores = []
    for pn, rn, _ in matches:
        pt, rt = _norm_text(pn), _norm_text(rn)
        if not pt and not rt:
            continue
        text_scores.append(SequenceMatcher(None, pt, rt).ratio())
    for i, (pn, _) in enumerate(pred_nodes):
        if i not in used_p and _norm_text(pn):
            text_scores.append(0.0)
    for i, (rn, _) in enumerate(ref_nodes):
        if i not in used_r and _norm_text(rn):
            text_scores.append(0.0)
    text_accuracy = sum(text_scores) / len(text_scores) if text_scores else 1.0

    # 3 & 4. Connection topology (25%) and arrow direction accuracy (15%).
    pred_to_ref = {pn['id']: rn['id'] for pn, rn, _ in matches}
    ref_id_map = {rn['id']: rn['id'] for rn, _ in ref_nodes}
    pred_edges = _canonical_edges(predicted, pred_to_ref)
    ref_edges = _canonical_edges(reference, ref_id_map)

    pred_pairs = Counter((u, v) for u, v, *_ in pred_edges)
    ref_pairs = Counter((u, v) for u, v, *_ in ref_edges)
    pair_overlap = sum((pred_pairs & ref_pairs).values())
    total_pred_edges = len(predicted.get('edges', []))
    total_ref_edges = len(reference.get('edges', []))
    if total_pred_edges == 0 and total_ref_edges == 0:
        connection_accuracy = 1.0
        arrow_accuracy = 1.0
        reversed_edges = []
    elif total_pred_edges == 0 or total_ref_edges == 0:
        connection_accuracy = 0.0
        arrow_accuracy = 0.0
        reversed_edges = []
    else:
        connection_accuracy = 2 * pair_overlap / (total_pred_edges + total_ref_edges)
        ref_pol_counts = Counter((u, v, au, av) for u, v, au, av, _ in ref_edges)
        exact_arrow = 0
        reversed_edges = []
        remaining_ref = Counter(ref_pol_counts)
        for u, v, au, av, idx in pred_edges:
            if remaining_ref[(u, v, au, av)] > 0:
                remaining_ref[(u, v, au, av)] -= 1
                exact_arrow += 1
            elif remaining_ref[(u, v, av, au)] > 0 and au != av:
                reversed_edges.append(idx)
        arrow_accuracy = 2 * exact_arrow / (total_pred_edges + total_ref_edges)

    # 5. Layout fidelity (10%): mean IoU weighted by node detection F1.
    layout_fidelity = (sum(iou for _, _, iou in matches) / len(matches) * node_f1) if matches else (
        1.0 if n_pred == n_ref == 0 else 0.0
    )

    # 6. Style fidelity (10%): fill, stroke, dash, corner rounding agreement.
    style_scores = []
    for pn, rn, _ in matches:
        if pn.get('type') == 'text' and rn.get('type') == 'text':
            continue
        checks = [
            _color_match(pn.get('fill', '#C6D8F0'), rn.get('fill', '#C6D8F0')),
            _color_match(pn.get('stroke', '#00B0F0'), rn.get('stroke', '#00B0F0')),
            1.0 if (pn.get('dash') or 1) == (rn.get('dash') or 1) else 0.0,
            1.0 if bool(pn.get('roundPx')) == bool(rn.get('roundPx')) else 0.0,
        ]
        style_scores.append(sum(checks) / len(checks))
    style_fidelity = (sum(style_scores) / len(style_scores) * node_f1) if style_scores else (
        1.0 if n_pred == n_ref == 0 else 0.0
    )

    dimensions = {
        'shape_accuracy': round(shape_accuracy, 4),
        'text_accuracy': round(text_accuracy, 4),
        'connection_accuracy': round(connection_accuracy, 4),
        'arrow_accuracy': round(arrow_accuracy, 4),
        'layout_fidelity': round(layout_fidelity, 4),
        'style_fidelity': round(style_fidelity, 4),
    }
    overall = round(100.0 * sum(dimensions[k] * w_map[k] for k in DEFAULT_WEIGHTS), 3)
    return {
        'overall_score': overall,
        'dimensions': dimensions,
        'weights': {k: round(w_map[k], 4) for k in DEFAULT_WEIGHTS},
        'details': {
            'matched_nodes': len(matches),
            'predicted_nodes': n_pred,
            'reference_nodes': n_ref,
            'predicted_edges': total_pred_edges,
            'reference_edges': total_ref_edges,
            'reversed_edges': reversed_edges,
            'missing_nodes': [rn['id'] for i, (rn, _) in enumerate(ref_nodes) if i not in used_r],
            'extra_nodes': [pn['id'] for i, (pn, _) in enumerate(pred_nodes) if i not in used_p],
        },
    }


def compare(reference, preview, aspect_mode='fit', model=None, reference_model=None):
    size = comparison_size(reference, preview)
    if min(size) < 2:
        raise ValueError('Image too narrow for scoring.')
    result = quality(load_image(reference, size, aspect_mode), load_image(preview, size), model)
    output = dict(comparison_size=size, aspect_mode=aspect_mode, **result)
    if model is not None:
        arrows = check_arrows(reference, model, aspect_mode)
        output['arrow_check'] = arrows
        if arrows['checked'] > 0 and arrows['reversed']:
            # Reflect confirmed arrow polarity errors explicitly without hiding raw visual similarity.
            penalty = 15.0 * (1.0 - arrows['arrow_consistency'])
            output['semantic_adjusted_score'] = round(max(0.0, output['score'] - penalty), 3)
        else:
            output['semantic_adjusted_score'] = output['score']
    if model is not None and reference_model is not None:
        output['semantic_evaluation'] = evaluate_models(model, reference_model)
    return output


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', nargs='?', type=Path)
    parser.add_argument('preview', nargs='?', type=Path)
    parser.add_argument('--aspect-mode', choices=('fit', 'strict', 'stretch'), default='fit')
    parser.add_argument('--model', type=Path, help='Reconstructed diagram JSON for arrow & region checks')
    parser.add_argument('--ref-model', type=Path, help='Ground-truth diagram JSON for 6-dimension semantic evaluation')
    args = parser.parse_args()
    pred_model = json.loads(args.model.read_text(encoding='utf-8-sig')) if args.model else None
    ref_model = json.loads(args.ref_model.read_text(encoding='utf-8-sig')) if args.ref_model else None
    if args.reference and args.preview:
        print(json.dumps(compare(args.reference, args.preview, args.aspect_mode, pred_model, ref_model),
                         ensure_ascii=False, indent=2))
    elif pred_model is not None and ref_model is not None:
        print(json.dumps(evaluate_models(pred_model, ref_model), ensure_ascii=False, indent=2))
    else:
        parser.error('Provide reference and preview images, or --model with --ref-model.')
