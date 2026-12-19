"""Value: binds the pinned v6 fixture to an exact content digest and source bytes; seam=none."""
import hashlib
import json
import os
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "tests/fixtures/protocol/pinned_v6.json"
PINS = ROOT / "docs/reference/pins.json"
NAMES = {
    "SYNC_REQUEST": "sync_request",
    "SYNC_REPLY": "sync_reply",
    "INPUT": "input",
    "INPUT_ACK": "input_ack",
    "QUALITY_REPORT": "quality_report",
    "QUALITY_REPLY": "quality_reply",
    "CHECKSUM_REPORT": "checksum_report",
    "KEEP_ALIVE": "keep_alive",
    "FLOOR_REQUEST": "floor_request",
    "FLOOR_REPLY": "floor_reply",
    "JOIN_REQUEST": "join_request",
    "STATE_SNAPSHOT": "state_snapshot",
    "STATE_SNAPSHOT_ACK": "state_snapshot_ack",
    "REACTIVATE_SLOT": "reactivate_slot",
    "REACTIVATE_SLOT_ACK": "reactivate_slot_ack",
    "JOIN_COMMITTED": "join_committed",
    "JOIN_ABORTED": "join_aborted",
    "GOODBYE": "goodbye",
    "DROP_PREPARE": "drop_prepare",
    "DROP_REPORT": "drop_report",
    "DROP_BACKFILL": "drop_backfill",
    "DROP_COMMIT": "drop_commit",
    "DROP_ABORT": "drop_abort",
}


def load() -> tuple[dict, dict[str, bytes]]:
    document = json.loads(FIXTURE.read_text(encoding="utf-8"))
    packets = {
        key: bytes.fromhex("".join(value) if isinstance(value, list) else value)
        for key, value in document["packets"].items()
    }
    return document, packets


def content_digest(packets: dict[str, bytes]) -> str:
    digest = hashlib.sha256()
    for key in sorted(packets):
        raw = packets[key]
        digest.update(key.encode())
        digest.update(b"\n")
        digest.update(str(len(raw)).encode())
        digest.update(b"\n")
        digest.update(raw.hex().encode())
        digest.update(b"\n")
    return digest.hexdigest()


class PinnedV6FixtureTests(unittest.TestCase):
    def test_fixture_content_digest_is_exact(self):
        document, packets = load()
        self.assertEqual(23, len(packets))
        self.assertEqual(document["provenance"]["content_sha256"], content_digest(packets))

    def test_fixture_bytes_match_the_pinned_source(self):
        manifest = json.loads(PINS.read_text(encoding="utf-8"))
        revision = manifest["sources"]["fortress"]["revision"]
        source = ROOT / ".cache/reference" / f"fortress-rollback-{revision}" / "src/network/wire_golden_v6.rs"
        document, packets = load()
        self.assertEqual(document["provenance"]["revision"], revision)
        if not source.is_file():
            if os.environ.get("FORTRESS_REQUIRE_PINNED_SOURCE"):
                self.fail(f"pinned source missing: {source}")
            self.skipTest("pinned source not extracted")
        self.assertEqual(document["provenance"]["sha256"], hashlib.sha256(source.read_bytes()).hexdigest())
        text = source.read_text(encoding="utf-8")
        source = {}
        for match in re.finditer(r"const ([A-Z_]+): &\[u8\] = &\[(.*?)\];", text, re.S):
            name = NAMES.get(match.group(1))
            if name is not None:
                source[name] = bytes(int(token, 16) for token in re.findall(r"0x([0-9A-Fa-f]{2})", match.group(2)))
        self.assertEqual(set(packets), set(source))
        for name in sorted(packets):
            self.assertEqual(source[name], packets[name], name)


if __name__ == "__main__":
    unittest.main()
