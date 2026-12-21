"""Compare a reference and a reconstruction locally without starting Visio."""

import argparse
import json
from pathlib import Path

if __package__:
    from .visual_correct import comparison_size, load_image, quality
else:
    from visual_correct import comparison_size, load_image, quality


def compare(reference, preview, aspect_mode='fit'):
    size = comparison_size(reference, preview)
    if min(size) < 2:
        raise ValueError('Image too narrow for scoring.')
    result = quality(load_image(reference, size, aspect_mode), load_image(preview, size))
    return dict(comparison_size=size, aspect_mode=aspect_mode, **result)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    parser.add_argument('preview', type=Path)
    parser.add_argument('--aspect-mode', choices=('fit', 'strict', 'stretch'), default='fit')
    args = parser.parse_args()
    print(json.dumps(compare(args.reference, args.preview, args.aspect_mode), indent=2))
