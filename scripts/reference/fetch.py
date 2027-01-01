#!/usr/bin/env python3
"""Fetch immutable development references; reject corrupt caches even offline."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import tarfile
import tempfile
import time
import urllib.error
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[2]
CACHE = ROOT / '.cache/reference'
MANIFEST = ROOT / 'docs/reference/pins.json'


def load_manifest(path=MANIFEST):
    return parse_manifest(path.read_bytes())


def parse_manifest(contents):
    data = json.loads(contents.decode('utf-8'))
    if data.get('schema_version') != 1:
        raise ValueError('unsupported pin manifest schema')
    for name, source in data['sources'].items():
        if not re.fullmatch(r'[0-9a-f]{40}', source['revision']):
            raise ValueError(f'{name}: missing or invalid source revision')
        if not source['archive']['url'].endswith('/' + source['revision']):
            raise ValueError(f'{name}: archive URL disagrees with revision')
        review = source.get('review')
        if review is not None and not isinstance(review, dict):
            raise ValueError(f'{name}: review bookkeeping must be an object')
        if isinstance(review, dict):
            # Drift bookkeeping (#51): every recorded observation is bound to the
            # revisions and digests it was produced from, so a malformed entry is
            # a manifest error, never silently accepted history.
            for field in ('observed_revision', 'advanced_from'):
                if field in review and not re.fullmatch(r'[0-9a-f]{40}', str(review[field])):
                    raise ValueError(f'{name}: invalid review {field}')
            for field in ('observed_on', 'advanced_on'):
                if field in review and not re.fullmatch(r'\d{4}-\d{2}-\d{2}', str(review[field])):
                    raise ValueError(f'{name}: invalid review {field}')
            for field in ('report_sha256', 'archive_sha256'):
                if field in review and not re.fullmatch(r'[0-9a-f]{64}', str(review[field])):
                    raise ValueError(f'{name}: invalid review {field}')
    for pin in [s['archive'] for s in data['sources'].values()] + list(data['artifacts'].values()):
        size = {'sha256': 64, 'sha512': 128}.get(pin['algorithm'])
        if size is None or not re.fullmatch('[0-9a-f]{' + str(size) + '}', pin['digest']):
            raise ValueError('invalid artifact digest')
    return data


def digest(path, algorithm='sha256'):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, algorithm).hexdigest()


def _copy_bounded(source, output, max_bytes, name):
    if max_bytes is None:
        shutil.copyfileobj(source, output)
        return
    if type(max_bytes) is not int or max_bytes < 0:
        raise ValueError('download byte limit must be a nonnegative integer')
    remaining = max_bytes + 1
    while remaining > 0:
        chunk = source.read(min(65536, remaining))
        if not chunk:
            break
        output.write(chunk)
        remaining -= len(chunk)
    if remaining == 0:
        raise ValueError(f'download exceeds the {max_bytes}-byte limit: {name}')


def fetch(pin, name, offline=False, cache=CACHE, max_bytes=None):
    destination = cache / 'downloads' / name
    destination.parent.mkdir(parents=True, exist_ok=True)
    repository_source = ROOT / pin['repository_path'] if 'repository_path' in pin else None
    if repository_source is not None:
        verify(repository_source, pin)
    if not destination.exists():
        if offline and repository_source is None:
            raise FileNotFoundError(f'offline cache miss: {destination}')
        # Network failures are transient: retry the download with bounded backoff.
        # A digest mismatch is deterministic and is never retried.
        for attempt in range(4):
            temporary = None
            try:
                with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as output:
                    temporary = Path(output.name)
                    if repository_source is not None:
                        with repository_source.open('rb') as source:
                            _copy_bounded(source, output, max_bytes, name)
                    else:
                        with urllib.request.urlopen(pin['url'], timeout=60) as response:
                            _copy_bounded(response, output, max_bytes, name)
                verify(temporary, pin)
                temporary.replace(destination)
                break
            except (urllib.error.URLError, ConnectionError, TimeoutError) as error:
                if temporary is not None:
                    temporary.unlink(missing_ok=True)
                if attempt == 3:
                    raise
                delay = 10 * (attempt + 1)
                print(f'fetch: {name}: transient failure, retry {attempt + 1} of 3 in {delay}s: {error}',
                      file=sys.stderr, flush=True)
                time.sleep(delay)
            except BaseException:
                if temporary is not None:
                    temporary.unlink(missing_ok=True)
                raise
    verify(destination, pin)
    return destination


def verify(path, pin):
    actual = digest(path, pin['algorithm'])
    if actual != pin['digest']:
        raise ValueError(f'digest mismatch: {path}: expected {pin["digest"]}, got {actual}')


def prepare_zip(archive, destination, executable_members=()):
    """Publish verified archive members without truncating executable inodes.

    Callers first verify the immutable archive with fetch(). Equal members retain
    their inode and timestamps; changed members are replaced atomically. Concurrent
    preparers of the same pin can publish identical bytes without a shared lock.
    """
    destination.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive) as package:
        members = package.infolist()
        names = [member.filename for member in members]
        if len(set(names)) != len(names):
            raise ValueError('duplicate ZIP member')
        for member in members:
            relative = Path(member.filename)
            if relative.is_absolute() or '..' in relative.parts or not relative.parts:
                raise ValueError('unsafe ZIP member')
            path = destination / relative
            if any(parent.is_symlink() for parent in (path, *path.parents)):
                raise ValueError('symlinked ZIP destination')
            if member.is_dir():
                path.mkdir(parents=True, exist_ok=True)
                continue
            mode = 0o755 if member.filename in executable_members else (member.external_attr >> 16) & 0o777 or 0o644
            expected = None
            if path.is_file():
                with package.open(member) as source:
                    expected = hashlib.file_digest(source, 'sha256').hexdigest()
                if digest(path) == expected:
                    if path.stat().st_mode & 0o7777 != mode:
                        path.chmod(mode)
                    continue
            path.parent.mkdir(parents=True, exist_ok=True)
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
                temporary = Path(output.name)
                try:
                    hasher = hashlib.sha256()
                    with package.open(member) as source:
                        while block := source.read(1024 * 1024):
                            hasher.update(block)
                            output.write(block)
                    output.close()
                    copied = hasher.hexdigest()
                    if (expected is not None and copied != expected) or digest(temporary) != copied:
                        raise ValueError('ZIP member changed during preparation')
                    temporary.chmod(mode)
                    temporary.replace(path)
                finally:
                    temporary.unlink(missing_ok=True)


def same_tree(expected, actual):
    """Compare all entries and bytes; metadata alone never establishes source integrity."""
    if not actual.is_dir() or actual.is_symlink():
        return False
    left = {path.relative_to(expected): path for path in expected.rglob('*')}
    right = {path.relative_to(actual): path for path in actual.rglob('*')}
    if left.keys() != right.keys():
        return False
    for relative, path in left.items():
        other = right[relative]
        if path.is_symlink() or other.is_symlink():
            if not (path.is_symlink() and other.is_symlink() and path.readlink() == other.readlink()):
                return False
        elif path.is_dir():
            if not other.is_dir():
                return False
        elif not other.is_file() or path.stat().st_mode != other.stat().st_mode or digest(path) != digest(other):
            return False
    return True


def retain_verified_tree(expected, destination):
    """Keep unchanged mtimes for Cargo; replace any altered extraction from verified bytes."""
    if same_tree(expected, destination):
        return
    if destination.is_symlink() or destination.is_file():
        destination.unlink()
    elif destination.exists():
        shutil.rmtree(destination)
    shutil.move(str(expected), destination)


def sources(data, offline=False, cache=CACHE):
    """Re-extract verified archives and retain only byte-identical source caches."""
    result = {}
    for name, source in data['sources'].items():
        archive = fetch(source['archive'], name + '.tar.gz', offline, cache)
        with tempfile.TemporaryDirectory(dir=cache) as temporary:
            with tarfile.open(archive) as tar:
                members = tar.getmembers()
                if not members or any(m.name.split('/')[0] != source['root'] for m in members):
                    raise ValueError(f'{name}: unexpected source archive root')
                tar.extractall(temporary, filter='data')
            destination = cache / source['root']
            retain_verified_tree(Path(temporary) / source['root'], destination)
        result[name] = destination
        print(f'{name}: verified {source["revision"]} {source["archive"]["digest"]}')
    lock = result['fortress'] / 'Cargo.lock'
    if digest(lock) != data['rust']['lockfile_sha256']:
        raise ValueError('Fortress Cargo.lock differs from reviewed pin')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--artifact', help='download one named tools artifact instead of sources')
    args = parser.parse_args()
    data = load_manifest()
    if args.artifact:
        print(fetch(data['artifacts'][args.artifact], args.artifact, args.offline))
    else:
        sources(data, args.offline)


if __name__ == '__main__':
    main()
