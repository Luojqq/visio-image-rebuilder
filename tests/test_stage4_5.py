"""Tests for Stage 4 (workbench reliability) and Stage 5 (scientific recognition & multi-dimensional evaluation)."""

import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from urllib.request import Request, urlopen

import cv2 as cv
import numpy as np
from PIL import Image, ImageDraw

from scripts import image_to_diagram as parser
from scripts import studio_server
from scripts import studio_tasks as tasks
from scripts.science_symbols import classify_control_role, latex_to_unicode, unicode_to_latex
from scripts.visual_score import check_arrows, compare, evaluate_models


class Stage4ReliabilityTests(unittest.TestCase):
    def test_workspace_save_restore_and_storage_cleanup(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            job = root / ('a' * 32)
            job.mkdir()
            (job / 'source.png').write_bytes(b'png')
            model = {'version': 1, 'canvas': {'width': 200, 'height': 100},
                     'nodes': [{'id': 'n1', 'type': 'rectangle', 'bounds': [10, 10, 80, 40], 'text': 'v1'}],
                     'edges': []}
            tasks.save(root, {'id': job.name, 'name': 'demo.png', 'output': 'out1', 'model': model})
            model2 = json.loads(json.dumps(model))
            model2['nodes'][0]['text'] = 'v2'
            time.sleep(0.005)
            tasks.save(root, {'id': job.name, 'name': 'demo.png', 'output': 'out1', 'model': model2})
            restored = tasks.restore(root)
            self.assertEqual(len(restored), 1)
            self.assertEqual(restored[0]['model']['nodes'][0]['text'], 'v2')
            self.assertTrue(restored[0]['image'])

            # Create two completed runs and a zip archive; cleanup should preserve the newest export and latest snapshot.
            old_run = job / ('b' * 32)
            new_run = job / ('c' * 32)
            old_run.mkdir()
            (old_run / 'score.json').write_text('{}', encoding='utf8')
            time.sleep(0.02)
            new_run.mkdir()
            (new_run / 'score.json').write_text('{}', encoding='utf8')
            archive = root / 'old.zip'
            archive.write_bytes(b'zipdata')

            before = tasks.storage(root, clean=False)
            self.assertGreaterEqual(before['count'], 3)
            after = tasks.storage(root, clean=True)
            self.assertEqual(after['count'], 0)
            self.assertTrue((job / 'source.png').exists())
            self.assertTrue(new_run.exists())
            self.assertFalse(old_run.exists())
            self.assertFalse(archive.exists())
            self.assertEqual(len(list((job / 'history').glob('*.json'))), 1)

    def test_task_timeout_and_cancellation(self):
        with self.assertRaises(TimeoutError):
            tasks.run([sys.executable, '-c', 'import time; time.sleep(5)'], timeout=0.6)

        with self.assertRaises(InterruptedError):
            with tasks.task('cancel-me'):
                tasks.cancel('cancel-me')
                tasks.checkpoint()

    def test_studio_server_save_history_evaluate_and_remove(self):
        with tempfile.TemporaryDirectory() as temp, studio_server.server(output=Path(temp)) as app:
            threading.Thread(target=app.serve_forever, daemon=True).start()
            try:
                base = 'http://' + app.address

                def req(path, payload=None):
                    headers = {'Host': app.address, 'Origin': base, 'X-Studio': '1'}
                    data = json.dumps(payload).encode('utf8') if payload is not None else None
                    r = Request(base + path, data=data, headers=headers, method='POST' if data is not None else 'GET')
                    with urlopen(r) as resp:
                        return json.loads(resp.read().decode('utf8'))

                model = {'version': 1, 'canvas': {'width': 300, 'height': 160},
                         'nodes': [
                             {'id': 'a', 'type': 'rectangle', 'bounds': [20, 40, 90, 60], 'text': 'PID'},
                             {'id': 'b', 'type': 'ellipse', 'bounds': [180, 40, 80, 60], 'text': 'Σ'},
                         ],
                         'edges': [{'from': 'a', 'to': 'b', 'arrow': 5}]}
                imported = req('/import', model)
                self.assertIn('id', imported)
                req('/save', {'id': imported['id'], 'name': 'test.json', 'output': 'demo', 'model': model})
                workspace = req('/workspace')
                self.assertEqual(len(workspace), 1)
                self.assertEqual(workspace[0]['id'], imported['id'])
                history = req('/history', {'id': imported['id']})
                self.assertEqual(len(history), 1)
                ev = req('/evaluate', {'model': model, 'reference': model})
                self.assertEqual(ev['overall_score'], 100.0)
                req('/remove', {'id': imported['id']})
                self.assertEqual(req('/workspace'), [])
            finally:
                app.shutdown()


class Stage5ScientificTests(unittest.TestCase):
    def test_latex_and_control_symbols(self):
        self.assertEqual(latex_to_unicode(r'\frac{1}{s}'), '1/s')
        self.assertEqual(latex_to_unicode(r'\alpha_1 + \beta_2 \leq \Delta^2'), 'α₁ + β₂ ≤ Δ²')
        self.assertEqual(latex_to_unicode(r'\frac{K_p + K_i/s}{1 + \tau s}'), '(Kₚ + Kᵢ/s)/(1 + τ s)')
        self.assertEqual(unicode_to_latex('α₁ + β₂'), r'\alpha_{1} + \beta_{2}')
        self.assertEqual(unicode_to_latex('1/s'), r'\frac{1}{s}')
        self.assertIsNone(unicode_to_latex('Ordinary Block Label'))
        self.assertEqual(classify_control_role({'type': 'rectangle', 'text': 'PID'}), 'pid')
        self.assertEqual(classify_control_role({'type': 'rectangle', 'text': '1/s'}), 'integrator')
        self.assertEqual(classify_control_role({'type': 'ellipse', 'text': 'Σ'}), 'sum')

    def test_scientific_shapes_recognition(self):
        img = Image.new('RGB', (900, 480), 'white')
        draw = ImageDraw.Draw(img)
        # Hexagon
        draw.polygon([(40, 90), (74, 40), (176, 40), (210, 90), (176, 140), (74, 140)],
                     fill='#DCEBFA', outline='black', width=2)
        # Trapezoid
        draw.polygon([(310, 140), (344, 40), (446, 40), (480, 140)],
                     fill='#FFE899', outline='black', width=2)
        # IO parallelogram
        draw.polygon([(580, 140), (614, 40), (750, 40), (716, 140)],
                     fill='#D8F3DC', outline='black', width=2)
        # Cylinder
        cx, cy, cw, ch, ry = 40, 260, 170, 110, 15
        draw.rectangle((cx, cy + ry, cx + cw, cy + ch - ry), fill='#E0EDFF', outline=None)
        draw.ellipse((cx, cy + ch - 2 * ry, cx + cw, cy + ch), fill='#E0EDFF', outline='black', width=2)
        draw.rectangle((cx + 1, cy + ry, cx + cw - 1, cy + ch - ry), fill='#E0EDFF', outline=None)
        draw.line((cx, cy + ry, cx, cy + ch - ry), fill='black', width=2)
        draw.line((cx + cw, cy + ry, cx + cw, cy + ch - ry), fill='black', width=2)
        draw.ellipse((cx, cy, cx + cw, cy + 2 * ry), fill='#E0EDFF', outline='black', width=2)
        # Predefined process
        px, py, pw, ph = 310, 260, 170, 110
        draw.rectangle((px, py, px + pw, py + ph), fill='#F3E8FF', outline='black', width=2)
        draw.line((px + 20, py, px + 20, py + ph), fill='black', width=2)
        draw.line((px + pw - 20, py, px + pw - 20, py + ph), fill='black', width=2)

        model = parser.parse(np.asarray(img), None)
        types = sorted(n['type'] for n in model['nodes'])
        self.assertEqual(types, ['cylinder', 'hexagon', 'io', 'process', 'trapezoid'])

    def test_nested_dashed_containers_and_crossing_jump(self):
        img = Image.new('RGB', (440, 280), 'white')
        draw = ImageDraw.Draw(img)
        # Outer dashed container + inner dashed container + inner box
        def dashed_rect(x, y, w, h):
            for t in range(x, x + w, 10):
                draw.line((t, y, min(t + 5, x + w), y), fill='black', width=2)
                draw.line((t, y + h, min(t + 5, x + w), y + h), fill='black', width=2)
            for t in range(y, y + h, 10):
                draw.line((x, t, x, min(t + 5, y + h)), fill='black', width=2)
                draw.line((x + w, t, x + w, min(t + 5, y + h)), fill='black', width=2)

        dashed_rect(20, 20, 400, 240)
        dashed_rect(45, 45, 350, 190)
        draw.rectangle((80, 100, 150, 160), outline='black', width=2, fill='#DCEBFA')
        draw.rectangle((290, 100, 360, 160), outline='black', width=2, fill='#DCEBFA')
        draw.rectangle((185, 55, 255, 95), outline='black', width=2, fill='#FFE899')
        draw.rectangle((185, 185, 255, 225), outline='black', width=2, fill='#FFE899')
        # Crossing orthogonal wires without a junction dot
        draw.line((150, 130, 290, 130), fill='black', width=2)
        draw.line((220, 95, 220, 185), fill='black', width=2)

        model = parser.parse(np.asarray(img), None)
        containers = [n for n in model['nodes'] if n.get('container')]
        self.assertEqual(len(containers), 2)
        self.assertGreater(containers[0]['bounds'][2], containers[1]['bounds'][2])
        self.assertEqual(len(model['edges']), 2)
        self.assertTrue(any(e.get('jump') for e in model['edges']))

    def test_feedback_loop_detection_and_multidimensional_reversed_arrow_score(self):
        ref = {
            'version': 1,
            'canvas': {'width': 440, 'height': 200},
            'nodes': [
                {'id': 'sum', 'type': 'ellipse', 'bounds': [30, 70, 50, 50], 'text': 'Σ', 'fill': '#FFFFFF'},
                {'id': 'pid', 'type': 'rectangle', 'bounds': [140, 65, 100, 60], 'text': 'PID', 'fill': '#DCEBFA'},
                {'id': 'plant', 'type': 'rectangle', 'bounds': [300, 65, 100, 60], 'text': '1/s', 'fill': '#D8F3DC'},
            ],
            'edges': [
                {'from': 'sum', 'to': 'pid', 'fromAnchor': [1, 0.5], 'toAnchor': [0, 0.5], 'arrow': 5, 'beginArrow': 0},
                {'from': 'pid', 'to': 'plant', 'fromAnchor': [1, 0.5], 'toAnchor': [0, 0.5], 'arrow': 5, 'beginArrow': 0},
                {'from': 'plant', 'to': 'sum', 'fromAnchor': [0.5, 1], 'toAnchor': [0.5, 1],
                 'via': [[350, 165], [55, 165]], 'arrow': 5, 'beginArrow': 0},
            ],
        }
        report = parser.review_report(ref, 'loop.png', 'en-US')
        self.assertEqual(len(report['feedback_loops']), 1)
        self.assertEqual(len(report['scientific_elements']), 3)

        # Identical model scores 100 across all 6 dimensions.
        exact = evaluate_models(ref, ref)
        self.assertEqual(exact['overall_score'], 100.0)
        self.assertEqual(exact['dimensions']['arrow_accuracy'], 1.0)

        # Reversing every arrow must drop arrow_accuracy to 0 while connection topology stays 1.0.
        reversed_model = json.loads(json.dumps(ref))
        for edge in reversed_model['edges']:
            edge['arrow'], edge['beginArrow'] = 0, 5
        rev_eval = evaluate_models(reversed_model, ref)
        self.assertEqual(rev_eval['dimensions']['connection_accuracy'], 1.0)
        self.assertEqual(rev_eval['dimensions']['arrow_accuracy'], 0.0)
        self.assertEqual(len(rev_eval['details']['reversed_edges']), 3)
        self.assertLessEqual(rev_eval['overall_score'], 85.0)

        # Verify image-based arrow sanity check catches a reversed arrow without ground-truth JSON.
        img = Image.new('RGB', (360, 160), 'white')
        draw = ImageDraw.Draw(img)
        draw.rectangle((20, 50, 110, 110), outline='black', width=2)
        draw.rectangle((240, 50, 330, 110), outline='black', width=2)
        draw.line((110, 80, 240, 80), fill='black', width=2)
        draw.polygon([(239, 80), (225, 73), (225, 87)], fill='black')
        correct_model = {
            'version': 1, 'canvas': {'width': 360, 'height': 160},
            'nodes': [
                {'id': 'a', 'type': 'rectangle', 'bounds': [20, 50, 90, 60]},
                {'id': 'b', 'type': 'rectangle', 'bounds': [240, 50, 90, 60]},
            ],
            'edges': [{'from': 'a', 'to': 'b', 'fromAnchor': [1, 0.5], 'toAnchor': [0, 0.5], 'arrow': 5, 'beginArrow': 0}],
        }
        wrong_model = json.loads(json.dumps(correct_model))
        wrong_model['edges'][0]['arrow'], wrong_model['edges'][0]['beginArrow'] = 0, 5
        with tempfile.TemporaryDirectory() as temp:
            ref_png = Path(temp) / 'ref.png'
            img.save(ref_png)
            ok = check_arrows(ref_png, correct_model)
            bad = check_arrows(ref_png, wrong_model)
            self.assertEqual((ok['checked'], ok['matched'], ok['reversed']), (1, 1, []))
            self.assertEqual((bad['checked'], bad['matched'], bad['reversed']), (1, 0, [0]))
            scored_bad = compare(ref_png, ref_png, model=wrong_model)
            self.assertEqual(scored_bad['score'], 100.0)
            self.assertLess(scored_bad['semantic_adjusted_score'], 90.0)
