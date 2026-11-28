"""Qualify WebKit canvas presentation without changing the Godot render loop."""

from hashlib import sha256
from io import BytesIO
from zipfile import ZipFile


_EXPLICIT_SWAP = b'explicitSwapControl:HEAP8[attributes+25]'
_EMULATED_SWAP = b'if(contextAttributes.explicitSwapControl&&!contextAttributes.renderViaOffscreenBackBuffer)'


def select_implicit_swap(glue, templates):
    """Let WebKit present the WebGL canvas after Godot's render callback."""
    with ZipFile(templates) as archive:
        web_release = archive.read('templates/web_nothreads_release.zip')
    with ZipFile(BytesIO(web_release)) as release:
        expected = release.read('godot.js')
    original = glue.read_bytes()
    if original != expected:
        raise ValueError('exported Web glue differs from the pinned release template')
    if original.count(_EXPLICIT_SWAP) != 1 or original.count(_EMULATED_SWAP) != 1:
        raise ValueError('pinned Web template lacks the expected Emscripten presentation branch')
    changed = original.replace(_EXPLICIT_SWAP, b'explicitSwapControl:false')
    glue.write_bytes(changed)
    return {'original_glue_sha256': sha256(original).hexdigest(), 'implicit_swap_glue_sha256': sha256(changed).hexdigest()}


def validate_rendering(result, profile):
    """Bind the presented pixels to the original history validated by the room witness."""
    if result.get('render_profile') != profile:
        raise ValueError('browser rendering profile differs from the requested profile')
    if profile == 'default':
        return
    for room in result['records']:
        for index, peer in enumerate(room['peers']):
            row = peer['result']['records'][0]
            withheld = room['recordingMode'] == 'withheld'
            # The withheld receiver's last verified canonical boundary is the hold start.
            if withheld:
                hold_start = row['asymmetric'][0]['base']
                canonical = next(event[-1] for event in row['callbacks'] if event[:2] == ['save', hold_start])
            else:
                canonical = row['history'][row['frames_submitted'] - 3]
            state = [64 + (byte >> 1) for byte in sha256(bytes.fromhex(canonical)).digest()[:3]] + [255]
            expected = {'initial': [[255, 0, 0, 255], [0, 255, 0, 255]], 'final': [[255, 0, 0, 255], state]}
            canvas = peer.get('canvas')
            if (canvas != expected or any(type(channel) is not int for sample in canvas.values() for pixel in sample for channel in pixel)):
                raise ValueError(f'rendered Godot canvas does not show both expected states in {room["recordingMode"]} peer {index}: '
                                 f'expected {expected}, got {canvas}')
