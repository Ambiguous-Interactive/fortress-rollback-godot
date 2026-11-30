"""Qualify WebKit canvas presentation without changing the Godot render loop."""

from hashlib import file_digest, sha256
from io import BytesIO
from zipfile import ZipFile


def validate_stock_template(export, templates):
    with ZipFile(templates) as archive:
        web_release = archive.read('templates/web_nothreads_release.zip')
    hashes = {}
    with ZipFile(BytesIO(web_release)) as release:
        for name, extension in (('javascript', 'js'), ('wasm', 'wasm')):
            filename = f'index.{extension}'
            with (export / filename).open('rb') as executed, release.open(f'godot.{extension}') as official:
                actual = file_digest(executed, 'sha256').hexdigest()
                if actual != file_digest(official, 'sha256').hexdigest():
                    raise ValueError(f'exported {filename} differs from the pinned Web release template')
            hashes[f'{name}_sha256'] = actual
    return hashes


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
