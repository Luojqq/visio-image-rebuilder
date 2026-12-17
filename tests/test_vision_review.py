import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import vision_review


class VisionReviewTests(unittest.TestCase):
    def test_upload_payload_and_parse_json_response(self):
        result = {'labels': [], 'icons': [], 'edges': [], 'overall_notes': []}

        class Response:
            def __enter__(self):
                return self

            def __exit__(self, *_):
                pass

            def read(self):
                return json.dumps({'choices': [{'message': {'content': json.dumps(result)}}]}).encode()

        with tempfile.TemporaryDirectory() as temp:
            image = Path(temp) / 'source.png'
            image.write_bytes(b'png bytes')

            def capture(request, timeout):
                self.assertEqual(request.full_url, 'https://example.test/v1/chat/completions')
                self.assertEqual(request.get_header('Authorization'), 'Bearer test-key')
                body = json.loads(request.data)
                url = body['messages'][0]['content'][1]['image_url']['url']
                self.assertTrue(url.startswith('data:image/png;base64,'))
                self.assertEqual(timeout, 120)
                return Response()

            with patch.object(vision_review.urllib.request, 'urlopen', capture):
                self.assertEqual(vision_review.review_image(
                    image, api_key='test-key', base_url='https://example.test/v1'), result)

    def test_requires_key_and_required_result_fields(self):
        with self.assertRaisesRegex(RuntimeError, 'OPENAI_API_KEY'):
            vision_review.review_image('missing.png', api_key='')

        class Response:
            def __enter__(self): return self
            def __exit__(self, *_): pass
            def read(self):
                return json.dumps({'choices': [{'message': {'content': '{}'}}]}).encode()

        with tempfile.TemporaryDirectory() as temp:
            image = Path(temp) / 'source.png'
            image.write_bytes(b'png')
            with patch.object(vision_review.urllib.request, 'urlopen', return_value=Response()):
                with self.assertRaisesRegex(ValueError, 'labels'):
                    vision_review.review_image(image, api_key='test-key')


if __name__ == '__main__':
    unittest.main()
