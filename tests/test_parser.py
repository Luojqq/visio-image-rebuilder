import json
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

import cv2 as cv
import numpy as np
from PIL import Image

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
        self.assertEqual(len(model['paths']), 1)
        self.assertEqual(model['paths'][0]['dash'], 2)
        self.assertAlmostEqual(model['paths'][0]['points'][0][1], 594, delta=2)
        edges = model['edges']
        self.assertEqual(len(edges), 19)
        self.assertEqual(sum(e['arrow'] == e['beginArrow'] == 4 for e in edges), 5)
        self.assertEqual(max(len(e['via']) for e in edges), 3)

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
