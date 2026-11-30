"""Value: reject an unexpected template or a canvas unrelated to canonical gameplay."""

import copy
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from browser.webrtc_rendered import validate_rendering, validate_stock_template


class RenderedWebKitEvidence(unittest.TestCase):
    def test_rendered_export_must_match_official_glue_and_wasm(self):
        web_release = BytesIO()
        originals = {'godot.js': b'glue', 'godot.wasm': b'wasm'}
        with ZipFile(web_release, 'w') as release:
            for name, content in originals.items():
                release.writestr(name, content)
        with tempfile.TemporaryDirectory() as directory:
            export = Path(directory)
            templates = export / 'templates.zip'
            with ZipFile(templates, 'w') as archive:
                archive.writestr('templates/web_nothreads_release.zip', web_release.getvalue())
            for name, content in originals.items():
                (export / name.replace('godot.', 'index.')).write_bytes(content)
            self.assertEqual(validate_stock_template(export, templates),
                             {'javascript_sha256': sha256(b'glue').hexdigest(), 'wasm_sha256': sha256(b'wasm').hexdigest()})
            for name, content in originals.items():
                changed = export / name.replace('godot.', 'index.')
                changed.write_bytes(b'changed')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, str(changed.name)):
                    validate_stock_template(export, templates)
                changed.write_bytes(content)

    def test_rendered_canvas_requires_distinct_initial_and_canonical_pixels_at_each_endpoint(self):
        start = [[255, 0, 0, 255], [0, 255, 0, 255]]
        canonical = '0102'
        finish = [[255, 0, 0, 255], [64 + (part >> 1) for part in sha256(bytes.fromhex(canonical)).digest()[:3]] + [255]]
        row = {'history': ['00'] * 254 + [canonical], 'callbacks': [['save', 144, canonical]],
               'frames_submitted': 257, 'asymmetric': [{'base': 144}]}
        peer = {'result': {'records': [row]}, 'canvas': {'initial': start, 'final': finish}}
        result = {'render_profile': 'pinned', 'records': [
            {'recordingMode': mode, 'peers': [copy.deepcopy(peer), copy.deepcopy(peer)]} for mode in ('changing', 'neutral', 'withheld')]}
        validate_rendering(result, 'pinned')
        for damaged in (None, {'initial': start, 'final': start}, {'initial': finish, 'final': finish}, {'initial': start, 'final': [[0] * 4, finish[1]]}):
            changed = copy.deepcopy(result)
            changed['records'][2]['peers'][1]['canvas'] = damaged
            with self.subTest(damaged=damaged), self.assertRaisesRegex(ValueError, 'canvas does not show'):
                validate_rendering(changed, 'pinned')
        with self.assertRaisesRegex(ValueError, 'requested profile'):
            validate_rendering(result, 'default')
