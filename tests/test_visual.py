import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np
from PIL import Image, ImageDraw

from scripts import visual_correct as visual


def picture(bounds, color='#DCEBFA'):
    image = Image.new('RGB', (320, 180), 'white')
    x, y, w, h = bounds
    ImageDraw.Draw(image).rectangle((x, y, x+w-1, y+h-1), fill=color, outline='black', width=2)
    return np.asarray(image, dtype=np.float32)


class VisualTests(unittest.TestCase):
    def setUp(self):
        self.initial = [94, 62, 118, 60]
        self.target = [80, 50, 130, 70]
        self.node = {'id': 'n', 'type': 'rectangle', 'bounds': self.initial, 'fill': '#FADCDC'}
        self.model = {'version': 1, 'canvas': {'width': 320, 'height': 180},
                      'nodes': [self.node], 'edges': []}
        self.preview = picture(self.initial, self.node['fill'])
        self.reference = picture(self.target)

    def test_position_size_fill_and_input_preservation(self):
        result, changes, review = visual.propose(self.model, self.reference, self.preview, 20, True)
        self.assertEqual(len(changes), 1)
        self.assertEqual(review, [])
        self.assertEqual(result['nodes'][0]['bounds'], self.target)
        self.assertEqual(result['nodes'][0]['fill'], '#DCEBFA')
        self.assertEqual(self.node['bounds'], self.initial)
        self.assertEqual(self.node['fill'], '#FADCDC')

    def test_preserve_colors_and_locked_nodes(self):
        result, _, _ = visual.propose(self.model, self.reference, self.preview, 20, False)
        self.assertEqual(result['nodes'][0]['fill'], self.node['fill'])
        self.node['locked'] = True
        self.assertEqual(visual.propose(self.model, self.reference, self.preview, 20, True)[1], [])

    def test_new_collision_skipped(self):
        self.model['nodes'].append({'id': 'b', 'type': 'text', 'text': 'B',
                                    'bounds': [60, 50, 28, 40], 'locked': True})
        _, changes, review = visual.propose(self.model, self.reference, self.preview, 20, True)
        self.assertEqual(changes, [])
        self.assertEqual(review, ['n'])

    def test_shrinking_below_corner_diameter_is_skipped(self):
        self.node['roundPx'] = 30
        reference = picture([94, 62, 118, 50])
        _, changes, review = visual.propose(self.model, reference, self.preview, 20, False)
        self.assertEqual((changes, review), ([], ['n']))

    def test_nested_node_stays_inside_frame(self):
        frame = dict(id='parent', type='rectangle', bounds=[30, 30, 240, 120])
        self.model['nodes'].insert(0, frame)
        result, changes, _ = visual.propose(self.model, self.reference, self.preview, 20, True)
        self.assertEqual([c['id'] for c in changes], ['n'])
        self.assertEqual(result['nodes'][0], frame)
        self.assertEqual(result['nodes'][1]['bounds'], self.target)
        self.assertFalse(visual.safe_move(self.model['nodes'], self.node, [20, 30, 120, 70]))

    def test_good_edit_survives_bad_neighbor(self):
        self.check_partial_acceptance(60)

    def test_overlapping_comparison_windows_use_separate_renders(self):
        self.check_partial_acceptance(31)

    def check_partial_acceptance(self, neighbor_x):
        nodes = [dict(id=key, type='rectangle', bounds=[x, 10, 20, 20])
                 for key, x in [('good', 10), ('bad', neighbor_x)]]
        changes = [dict(id=n['id'], before=n, after=dict(n, fill='#000000')) for n in nodes]
        reference = np.full((40, 100, 3), 255, np.float32)
        preview = reference.copy()
        reference[10:30, 10:30] = 0

        def render(model, folder):
            folder.mkdir()
            image = preview.copy()
            for node in model['nodes']:
                if node.get('fill'):
                    x = node['bounds'][0]
                    image[10:30, x:x+20] = 0
            Image.fromarray(image.astype('uint8')).save(folder / 'diagram.png')

        record = {}
        with tempfile.TemporaryDirectory() as temp, patch.object(visual, 'render', render):
            _, result, _, error = visual.verify_changes(
                dict(nodes=nodes, canvas=dict(width=100, height=40)), changes, reference, preview,
                np.abs(reference-preview).mean(axis=2),
                Path(temp) / '1', record)
        self.assertEqual(error.max(), 0)
        self.assertEqual(record['accepted_ids'], ['good'])
        self.assertEqual(record['rejected_ids'], ['bad'])
        self.assertEqual(record['trials'][0]['ids'], ['good'] if neighbor_x == 31 else ['good', 'bad'])
        self.assertLess(record['trials'][0]['local_delta']['good'], 0)
        self.assertEqual(result['nodes'][1], nodes[1])

    def test_ambiguous_and_blank_matches(self):
        patch_image = np.zeros((40, 80), dtype=np.float32)
        patch_image[10:30, 12:28] = 100
        twins = patch_image + np.roll(patch_image, 32, axis=1)
        self.assertIsNone(visual.translation(twins, patch_image, [8, 6, 24, 28], 40))
        _, changes, review = visual.propose(self.model, self.preview * 0, self.preview, 20, True)
        self.assertEqual((changes, review), ([], ['n']))

    def test_worse_render_is_discarded_and_output_protected(self):
        def render(model, folder):
            folder.mkdir()
            (folder / 'diagram.json').write_text(json.dumps(model))
            pixels = self.preview if folder.name == 'initial' else np.zeros_like(self.preview)
            Image.fromarray(pixels.astype('uint8')).save(folder / 'diagram.png')

        with tempfile.TemporaryDirectory() as temp, patch.object(visual, 'render', render):
            root = Path(temp)
            model, reference, output = root / 'input.json', root / 'ref.png', root / 'result'
            model.write_text(json.dumps(self.model))
            Image.fromarray(self.reference.astype('uint8')).save(reference)
            report = visual.correct(model, reference, output, radius=20)
            self.assertEqual(report['stop'], 'no_improvement')
            self.assertEqual(report['final_mae'], report['initial_mae'])
            self.assertEqual(json.loads((output / 'diagram.json').read_text()), self.model)
            with self.assertRaises(FileExistsError):
                visual.correct(model, reference, output)
            with self.assertRaisesRegex(ValueError, 'aspect ratio'):
                visual.load_image(reference, (100, 100), 'strict')

    def test_aspect_fit_and_stretch_modes(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / 'wide.png'
            Image.new('RGB', (200, 100), 'black').save(source)
            fitted = visual.load_image(source, (100, 100), 'fit')
            stretched = visual.load_image(source, (100, 100), 'stretch')
            self.assertEqual(fitted.shape, (100, 100, 3))
            self.assertTrue(np.all(fitted[0] == 255))
            self.assertTrue(np.all(fitted[25:75] == 0))
            self.assertTrue(np.all(stretched == 0))
