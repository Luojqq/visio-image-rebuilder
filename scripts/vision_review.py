"""Optional multimodal semantic review for diagrams. Requires explicit CLI opt-in."""

import base64
import json
import os
import urllib.request
from pathlib import Path


def review_image(path, model='gpt-4o-mini', api_key=None, base_url=None):
    key = api_key or os.environ.get('OPENAI_API_KEY')
    if not key:
        raise RuntimeError('Set OPENAI_API_KEY to enable online image review.')
    endpoint = (base_url or os.environ.get('OPENAI_BASE_URL', 'https://api.openai.com/v1')).rstrip('/')
    image = Path(path)
    mime = 'image/jpeg' if image.suffix.lower() in {'.jpg', '.jpeg'} else 'image/png'
    encoded = base64.b64encode(image.read_bytes()).decode('ascii')
    payload = {
        'model': model,
        'messages': [{
            'role': 'user',
            'content': [
                {'type': 'text', 'text': (
                    'Review this diagram for OCR transcription, node and icon meanings, '
                    'arrow directions, junctions, and connectivity. Return JSON with keys '
                    'labels, icons, edges, and overall_notes. Each list item must include '
                    'a concise observation and a confidence from 0 to 1. Do not claim '
                    'certainty when the image is ambiguous. Preserve source text verbatim '
                    'when reporting OCR corrections.')},
                {'type': 'image_url', 'image_url': {'url': f'data:{mime};base64,{encoded}'}},
            ],
        }],
        'response_format': {'type': 'json_object'},
        'temperature': 0,
    }
    request = urllib.request.Request(
        endpoint + '/chat/completions',
        data=json.dumps(payload).encode('utf-8'),
        headers={'Authorization': f'Bearer {key}', 'Content-Type': 'application/json'},
        method='POST',
    )
    with urllib.request.urlopen(request, timeout=120) as response:
        result = json.loads(response.read())
    content = result['choices'][0]['message']['content']
    parsed = json.loads(content)
    for field in ('labels', 'icons', 'edges', 'overall_notes'):
        if field not in parsed:
            raise ValueError(f'Multimodal review response is missing {field!r}.')
    return parsed
