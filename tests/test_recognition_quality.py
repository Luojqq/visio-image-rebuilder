import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cv2 as cv
import numpy as np
from PIL import Image

from scripts import image_to_diagram as parser
from scripts.visual_correct import quality, verify_changes
from scripts.visual_score import compare


class RecognitionTests(unittest.TestCase):
    def test_tiny_low_contrast_and_reverse_polarity(self):
        for paper, ink in [(255, 210), (20, 255), (155, 30), (255, 0)]:
            with self.subTest(paper=paper, ink=ink):
                image = np.full((54, 120), paper, np.uint8)
                for x in (5, 90):
                    cv.rectangle(image, (x, 20), (x+20, 32), ink)
                cv.line(image, (25, 26), (90, 26), ink)
                for source in (image, cv.cvtColor(image, cv.COLOR_GRAY2RGB)):
                    model = parser.parse(source, None)
                    self.assertEqual(model['canvas']['width'], 120)
                    left, right = model['nodes']
                    wire, = model['edges']
                    self.assertEqual((wire['from'], wire['to']), (left['id'], right['id']))
                    self.assertAlmostEqual(right['bounds'][0], 90, delta=1)

    def test_dot_changes_connectivity(self):
        image = np.full((180, 180), 255, np.uint8)
        cv.line(image, (10, 90), (170, 90), 0)
        cv.line(image, (90, 10), (90, 170), 0)
        self.assertEqual(len(parser.parse(image, None)['edges']), 2)
        cv.circle(image, (90, 90), 3, 0, -1)
        model = parser.parse(image, None)
        dot, = [n for n in model['nodes'] if n['type'] == 'ellipse']
        self.assertEqual(len(model['edges']), 4)
        self.assertTrue(all(dot['id'] in (edge['from'], edge['to']) for edge in model['edges']))

    def test_label_match_respects_shape_and_nested_frames(self):
        frame = dict(id='frame', bounds=[0, 0, 160, 160], type='rectangle')
        for shape in ('ellipse', 'diamond'):
            child = dict(id='inner', bounds=[20, 20, 100, 100], type=shape)
            self.assertEqual(parser.label_owner([child, frame], [60, 60, 20, 12]), 'inner')
            self.assertEqual(parser.label_owner([child, frame], [21, 21, 10, 10]), 'frame')
        self.assertIsNone(parser.label_owner([frame], [145, 20, 28, 10]))

    def test_scientific_tokens_keep_reading_order(self):
        box = dict(id='gain', bounds=[0, 0, 180, 60], type='rectangle')
        words = [('β₂', [90, 18, 18, 16]), ('+', [70, 20, 10, 10]), ('α₁', [40, 18, 20, 16])]
        self.assertEqual(parser.labels([box], words, 180, 60), [])
        self.assertEqual(box['text'], 'α₁ + β₂')


class ScoringTests(unittest.TestCase):
    def test_missing_edges_shift_and_local_ranking(self):
        blank = np.full((120, 240, 3), 255, np.uint8)
        original = blank.copy()
        cv.rectangle(original, (20, 20), (80, 90), (0, 0, 0), 2)
        diagram = dict(canvas=dict(width=240, height=120), nodes=[
            dict(id='good', bounds=[150, 20, 60, 70]), dict(id='bad', bounds=[20, 20, 60, 70])])
        missing = quality(original, blank, diagram)
        self.assertEqual(missing['edge_f1'], 0)
        self.assertEqual(missing['regions'][0]['id'], 'bad')
        self.assertEqual(quality(blank, blank)['score'], 100)
        self.assertEqual(quality(original, original)['score'], 100)
        shifted = quality(original, np.roll(original, 12, axis=1))
        self.assertTrue(missing['score'] < shifted['score'] < 100)

    def test_color_gain_cannot_hide_missing_edges(self):
        reference = np.full((80, 120, 3), 255, np.float32)
        reference[20:60, 60:62] = 0
        initial = reference*.8
        error = np.abs(initial-reference).mean(axis=2)
        before = dict(id='n', bounds=[0, 0, 120, 80])
        model = dict(canvas=dict(width=120, height=80), nodes=[before])
        changes = [dict(id='n', before=before, after=dict(before, fill='#FFFFFF'))]

        def render(candidate, folder):
            folder.mkdir()
            Image.new('RGB', (120, 80), 'white').save(folder/'diagram.png')

        record = {}
        with tempfile.TemporaryDirectory() as temp, patch('scripts.visual_correct.render', render):
            best, *_ = verify_changes(model, changes, reference, initial, error, Path(temp)/'1', record)
        self.assertIsNone(best)
        self.assertLess(record['trials'][0]['mae'], error.mean())
        self.assertTrue(record['trials'][0]['score_regressed'])

    def test_compare_rescaled_reference(self):
        with tempfile.TemporaryDirectory() as temp:
            small, large = Path(temp)/'small.png', Path(temp)/'large.png'
            Image.new('RGB', (60, 30), 'black').save(small)
            Image.new('RGB', (120, 60), 'black').save(large)
            self.assertEqual(compare(small, large)['comparison_size'], (60, 30))
            self.assertEqual(compare(small, large)['score'], 100)
            self.assertEqual(compare(large, small)['score'], 100)
