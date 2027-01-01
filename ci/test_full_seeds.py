"""Run with python -B ci/test_full_seeds.py. No Linux kernel or network needed."""
import hashlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest


class SeedExchange(unittest.TestCase):
    def cli(self, *args, error=None):
        proc = subprocess.run([sys.executable, '-B', Path(__file__).with_name('full_seeds.py'),
                               *args, '--source-sha', 'e' * 40], capture_output=True, text=True)
        if error:
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn(error, proc.stderr)
        else:
            self.assertEqual(proc.returncode, 0, proc.stderr)

    def test_exchange(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            seeds = root / 'seeds'
            rules = root / 'vendor_fix618.py'
            rules.write_bytes(b'# rules v1')
            rule_id = hashlib.sha256(rules.read_bytes()).hexdigest()
            for i, part in enumerate(('net', 'fs', 'base', 'arch', 'devices', 'platform')):
                source = root / part
                d = source / str(i) / 'a'
                d.mkdir(parents=True)
                for suffix in ('M', 'R', 'stats'):
                    (d / ('xyztn40' + suffix)).write_bytes(part.encode())
                self.cli('pack-gki', '--part', part, '--ccache-dir', source, '--digest', 'a' * 64,
                         '--out', seeds / ('snow-seed-gki-' + part))
            for tree, k in [('mods8750', 'b'), ('mods8850', 'c')]:
                index = root / tree
                index.mkdir()
                (index / rule_id).write_text(k * 64 + '\n' + 'd' * 64 + '\n')
                self.cli('pack-vendor', '--tree', tree, '--index', index, '--rules', rules,
                         '--out', seeds / ('snow-seed-vendor-' + tree))

            def merge(name, digest='a' * 64, error=None):
                self.cli('merge', '--seeds-dir', seeds, '--rules', rules, '--digest', digest,
                         '--ccache-dir', root / name, '--vendor-scan-dir', root / 'scan', error=error)

            merge('complete')
            cache = root / 'complete'
            self.assertEqual(len(list(cache.rglob('*R'))), 6)
            self.assertEqual(len(list(cache.rglob('*M'))), 6)
            self.assertFalse(list(cache.rglob('*stats')))
            self.assertEqual((root / 'scan' / rule_id).read_text().splitlines(), [c * 64 for c in 'bcd'])
            merge('complete', error='fresh compiler cache')
            merge('wrong', digest='1' * 64, error='mismatch')
            part = seeds / 'snow-seed-gki-net'
            part.rename(root / 'missing')
            merge('incomplete', error='missing or unexpected seed')
            (root / 'missing').rename(part)
            data = part / 'cache.tar'
            data.write_bytes(b'corrupt')
            merge('tampered', error='mismatch')
            with tarfile.open(data, 'w') as archive:
                entry = tarfile.TarInfo('../outside')
                entry.size = 1
                archive.addfile(entry, io.BytesIO(b'x'))
            manifest = part / 'stamp.json'
            metadata = json.loads(manifest.read_text())
            metadata['sha256'] = hashlib.sha256(data.read_bytes()).hexdigest()
            manifest.write_text(json.dumps(metadata))
            merge('unsafe', error='invalid member')
            self.assertFalse((root / 'outside').exists())


if __name__ == '__main__':
    unittest.main()
