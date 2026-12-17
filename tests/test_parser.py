import io
import json
from collections import Counter
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

import cv2 as cv
import numpy as np
from PIL import Image, ImageDraw

from scripts import image_to_diagram as parser

EXAMPLES = Path(__file__).resolve().parents[1] / 'examples'


class ParserTests(unittest.TestCase):
    def test_pid_geometry_without_ocr(self):
        source = EXAMPLES / 'pid-source.png'
        with Image.open(source) as image, patch.object(parser, 'recognize') as ocr:
            model = parser.parse(np.asarray(image.convert('L')), None)
            ocr.assert_not_called()
        json.dumps(model)
        boxes = [n for n in model['nodes'] if n['stroke'] != 'none']
        self.assertEqual(len(boxes), 39)
        self.assertEqual(sum(n.get('dash') == 2 for n in boxes), 5)
        self.assertEqual(sum('roundPx' in n for n in boxes), 23)
        self.assertEqual(sum(p.get('dash') == 2 for p in model['paths']), 1)
        self.assertTrue(any(375 < x < 400 and 730 < y < 760
                            for p in model['paths'] for x, y in p['points']))
        self.assertEqual(model['paths'][0]['dash'], 2)
        self.assertAlmostEqual(model['paths'][0]['points'][0][1], 594, delta=2)
        edges = model['edges']
        self.assertEqual(len(edges), 19)
        self.assertEqual(sum(e['arrow'] == e['beginArrow'] == 4 for e in edges), 5)
        self.assertEqual(max(len(e['via']) for e in edges), 3)

    def test_scaled_and_compressed_pid_topology(self):
        reviewed = json.loads((EXAMPLES / 'pid.json').read_text(encoding='utf-8-sig'))

        def center(node):
            x, y, w, h = node['bounds']
            return np.array([x+w/2, y+h/2])

        def links(model, ids):
            # The same arrow may be encoded as a reversed edge with beginArrow.
            return Counter(tuple(sorted([(ids[e['from']], e.get('beginArrow', 0)),
                                         (ids[e['to']], e['arrow'])])) for e in model['edges'])

        expected = {n['id']: center(n) for n in reviewed['nodes'] if n['type'] == 'rectangle'}
        with Image.open(EXAMPLES / 'pid-source.png') as source:
            image = source.convert('RGB')
        samples = {s: image.resize((s, s), Image.Resampling.LANCZOS)
                   for s in (506, 512, 700, 759, 1012, 1265, 1518, 2024, 3036)}
        for quality in (95, 85, 75, 60):
            data = io.BytesIO()
            image.save(data, format='JPEG', quality=quality)
            samples[f'jpeg{quality}'] = Image.open(data).convert('RGB')
        for name, sample in samples.items():
            with self.subTest(sample=name):
                model = parser.parse(np.asarray(sample), None)
                self.assertEqual(model['canvas']['width'], sample.width)
                self.assertEqual(sum(n.get('dash') == 2 for n in model['nodes']), 5)
                self.assertEqual(sum('roundPx' in n for n in model['nodes']), 23)
                ids = {}
                for node in model['nodes']:
                    pos = center(node)*image.width/sample.width
                    dist, key = min((np.linalg.norm(pos-p), k) for k, p in expected.items())
                    self.assertLess(dist, 6)
                    ids[node['id']] = key
                self.assertCountEqual(ids.values(), expected.keys())
                self.assertEqual(links(model, ids), links(reviewed, {k: k for k in expected}))

    def test_large_labels_do_not_create_wires(self):
        for s in (1, 2, 4):
            with self.subTest(scale=s):
                image = np.full((200*s, 600*s), 255, np.uint8)
                for x, label in [(20, 'INPUT'), (380, 'DATA')]:
                    cv.rectangle(image, (x*s, 50*s), ((x+190)*s, 150*s), 0, 2*s)
                    cv.putText(image, label, ((x+15)*s, 115*s), cv.FONT_HERSHEY_SIMPLEX, 1.5*s, 0, 2*s)
                cv.line(image, (210*s, 100*s), (380*s, 100*s), 0, 2*s)
                model = parser.parse(image, None)
                self.assertEqual(len(model['nodes']), 2)
                self.assertEqual(len(model['edges']), 1)
                self.assertEqual(model['paths'], [])
                self.assertEqual(model['canvas']['height'], 200*s)

    def test_small_closed_nodes_are_not_letters(self):
        image = np.full((160, 600), 255, np.uint8)
        for x in (60, 100, 140):
            cv.rectangle(image, (x, 60), (x+30, 90), 0, 2)
        self.assertEqual(len(parser.parse(image, None)['nodes']), 3)

    def test_two_shapes_with_dashed_connector(self):
        image = Image.new('RGB', (400, 200), 'white')
        draw = ImageDraw.Draw(image)
        draw.ellipse((20, 50, 140, 150), outline='black', width=2, fill='#DCEBFA')
        draw.polygon([(320, 50), (380, 100), (320, 150), (260, 100)],
                     outline='black', width=2, fill='#FFE899')
        for x in range(140, 260, 10):
            draw.line((x, 100, x+5, 100), fill='black', width=2)
        model = parser.parse(np.asarray(image), None)
        self.assertCountEqual([(n['type'], n['fill']) for n in model['nodes']],
                              [('ellipse', '#DCEBFA'), ('diamond', '#FFE899')])
        edge, = model['edges']
        self.assertEqual(edge['dash'], 2)
        self.assertEqual((edge['fromAnchor'], edge['toAnchor']), ([1, .5], [0, .5]))
        self.assertEqual(model['paths'], [])

    def test_diagonal_arrow(self):
        image = Image.new('RGB', (400, 200), 'white')
        draw = ImageDraw.Draw(image)
        for x in (20, 260):
            draw.rectangle((x, 50, x+120, 150), outline='black', width=2, fill='#DCEBFA')
        draw.line((140, 100, 260, 135), fill='black', width=2)
        draw.polygon([(260, 135), (251, 128), (248, 136)], fill='black')
        model = parser.parse(np.asarray(image), None)
        edge, = model['edges']
        self.assertEqual((edge['beginArrow'], edge['arrow']), (0, 4))
        self.assertGreater(edge['toAnchor'][1], edge['fromAnchor'][1])
        self.assertEqual(len(model['nodes']), 2)
        self.assertTrue(all(n['fill'] == '#DCEBFA' for n in model['nodes']))

    def test_diagonal_strokes_and_gray_fill(self):
        for width in (1, 2, 3):
            for arrow in (False, True):
                with self.subTest(width=width, arrow=arrow):
                    image = Image.new('RGB', (400, 300), 'white')
                    draw = ImageDraw.Draw(image)
                    for x, y in [(20, 50), (260, 140)]:
                        draw.rectangle((x, y, x+120, y+100), outline='black', width=width, fill='#777777')
                    draw.line((140, 100, 260, 190), fill='black', width=width)
                    if arrow:
                        draw.polygon([(260, 190), (251, 178), (249, 188)], fill='black')
                    model = parser.parse(np.asarray(image), None)
                    edge, = model['edges']
                    self.assertEqual((edge['beginArrow'], edge['arrow']), (0, 4 if arrow else 0))
                    self.assertEqual([n['fill'] for n in model['nodes']], ['#777777']*2)

    def test_reviewed_download_matches_pid_model(self):
        model = json.loads((EXAMPLES / 'pid.json').read_text(encoding='utf-8-sig'))
        with ZipFile(EXAMPLES / 'pid.vsdx') as package:
            self.assertFalse(any(p.startswith('visio/media/') for p in package.namelist()))
            page = ET.fromstring(package.read('visio/pages/page1.xml'))
        shapes = page.findall('.//{*}Shape')
        self.assertEqual(len(shapes), sum(len(model[k]) for k in ('nodes', 'edges', 'paths')))
        named = {s.get('NameU'): s for s in shapes}
        for node in model['nodes']:
            shape = named['node_' + node['id']]
            if node.get('text'):
                self.assertEqual(''.join(shape.find('{*}Text').itertext()).strip(), node['text'])
        glue = {(c.get('FromSheet'), c.get('FromCell')): c.get('ToSheet')
                for c in page.findall('.//{*}Connect')}
        for index, edge in enumerate(model['edges'], 1):
            wire_id = named[f'edge_{index}'].get('ID')
            for cell, key in [('BeginX', 'from'), ('EndX', 'to')]:
                self.assertEqual(glue[wire_id, cell], named['node_' + edge[key]].get('ID'))

    def test_arrow_and_editable_labels(self):
        image = np.full((160, 300), 255, np.uint8)
        cv.rectangle(image, (10, 50), (85, 110), 0)
        cv.rectangle(image, (200, 50), (280, 110), 0)
        cv.line(image, (85, 80), (200, 80), 0)
        cv.fillConvexPoly(image, np.array([(199, 80), (189, 76), (189, 84)], np.int32), 0)
        words = [('输入', [24, 70, 30, 16]), ('Output', [212, 70, 50, 16])]
        with patch.object(parser, 'read_words', return_value=words):
            model = parser.parse(image)
        nodes = {n['id']: n['text'] for n in model['nodes']}
        edge, = model['edges']
        self.assertEqual((nodes[edge['from']], nodes[edge['to']]), ('输入', 'Output'))
        self.assertEqual((edge['fromAnchor'], edge['toAnchor']), ([1, .5], [0, .5]))
        self.assertEqual((edge['beginArrow'], edge['arrow']), (0, 4))

    def test_junction_and_crossing(self):
        trunk = ((0, 50), (100, 50))
        branches = list(parser.routes([trunk, ((50, 5), (50, 49))]))
        self.assertEqual(len(branches), 3)
        self.assertTrue(all((50, 50) in b for b in branches))
        crossing = ((50, 5), (50, 80))
        self.assertCountEqual(list(parser.routes([trunk, crossing])), [list(trunk), list(crossing)])

    def test_blank_image(self):
        with self.assertRaisesRegex(ValueError, 'No blocks'):
            parser.parse(np.full((160, 300), 255, np.uint8), None)

    def test_review_report_flags_text_arrows_and_unclassified_paths(self):
        model = {'nodes': [{'id': 'n1', 'text': 'Input'}, {'id': 'n2'}],
                 'edges': [{'from': 'n1', 'to': 'n2', 'arrow': 4}],
                 'paths': [{'points': [[1, 2], [3, 4]]}]}
        report = parser.review_report(model, 'reference.png', 'en-US')
        self.assertEqual(report['ocr']['labels'], [
            {'node': 'n1', 'text': 'Input', 'status': 'needs_manual_review'}])
        self.assertEqual(report['connectivity'][0]['status'], 'needs_manual_review')
        self.assertEqual(report['traced_paths'][0], {
            'path': 1, 'status': 'contour_only', 'meaning': None})
