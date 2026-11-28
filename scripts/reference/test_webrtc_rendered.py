"""Value: reject an unexpected template or a canvas unrelated to canonical gameplay."""

import copy
from hashlib import sha256
from io import BytesIO
from pathlib import Path
import tempfile
import unittest
from zipfile import ZipFile

from browser.webrtc_rendered import select_implicit_swap, validate_rendering


class RenderedWebKitEvidence(unittest.TestCase):
    def test_implicit_swap_changes_only_the_pinned_presentation_selector(self):
        selector = b'explicitSwapControl:HEAP8[attributes+25]'
        expected_branch = b'if(contextAttributes.explicitSwapControl&&!contextAttributes.renderViaOffscreenBackBuffer)'
        original = (b'function configure(){var contextAttributes={' + selector + b'};' + expected_branch
                    + b'{contextAttributes.renderViaOffscreenBackBuffer=true}return contextAttributes}')
        patched = original.replace(selector, b'explicitSwapControl:false')
        web_release = BytesIO()
        with ZipFile(web_release, 'w') as release:
            release.writestr('godot.js', original)
        with tempfile.TemporaryDirectory() as directory:
            glue = Path(directory) / 'index.js'
            templates = Path(directory) / 'templates.zip'
            with ZipFile(templates, 'w') as archive:
                archive.writestr('templates/web_nothreads_release.zip', web_release.getvalue())
            glue.write_bytes(original)
            self.assertEqual(select_implicit_swap(glue, templates), {
                'original_glue_sha256': sha256(original).hexdigest(),
                'implicit_swap_glue_sha256': sha256(patched).hexdigest(),
            })
            self.assertEqual(glue.read_bytes(), patched)
            mutated_body = original.replace(b'renderViaOffscreenBackBuffer=true', b'renderViaOffscreenBackBuffer=false')
            tokens_in_comment = b'/* ' + selector + b';' + expected_branch + b' */'
            for unsupported in (patched, mutated_body, tokens_in_comment):
                glue.write_bytes(unsupported)
                with self.subTest(unsupported=unsupported), self.assertRaisesRegex(ValueError, 'differs from the pinned release'):
                    select_implicit_swap(glue, templates)
                self.assertEqual(glue.read_bytes(), unsupported)

    def test_rendered_canvas_requires_distinct_initial_and_canonical_pixels_at_each_endpoint(self):
        start = [[255, 0, 0, 255], [0, 255, 0, 255]]
        canonical = '0102'
        finish = [[255, 0, 0, 255], [64 + (part >> 1) for part in sha256(bytes.fromhex(canonical)).digest()[:3]] + [255]]
        row = {'history': ['00'] * 254 + [canonical], 'callbacks': [['save', 144, canonical]],
               'frames_submitted': 257, 'asymmetric': [{'base': 144}]}
        peer = {'result': {'records': [row]}, 'canvas': {'initial': start, 'final': finish}}
        result = {'render_profile': 'implicit-swap', 'records': [
            {'recordingMode': mode, 'peers': [copy.deepcopy(peer), copy.deepcopy(peer)]} for mode in ('changing', 'neutral', 'withheld')]}
        validate_rendering(result, 'implicit-swap')
        for damaged in (None, {'initial': start, 'final': start}, {'initial': finish, 'final': finish}, {'initial': start, 'final': [[0] * 4, finish[1]]}):
            changed = copy.deepcopy(result)
            changed['records'][2]['peers'][1]['canvas'] = damaged
            with self.subTest(damaged=damaged), self.assertRaisesRegex(ValueError, 'canvas does not show'):
                validate_rendering(changed, 'implicit-swap')
        with self.assertRaisesRegex(ValueError, 'requested profile'):
            validate_rendering(result, 'pinned')
