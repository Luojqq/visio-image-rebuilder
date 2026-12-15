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
                visual.load_image(reference, (100, 100))
