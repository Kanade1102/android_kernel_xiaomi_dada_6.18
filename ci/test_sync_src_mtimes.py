"""Run with python -B ci/test_sync_src_mtimes.py."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from sync_src_mtimes import OLD_TS


class SyncSrcMtimesTests(unittest.TestCase):
    def test_save_and_apply(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / 'src'
            src.mkdir()
            same = src / 'a.c'
            diff = src / 'b.c'
            same.write_text('int a = 1;\n', encoding='utf-8')
            diff.write_text('int b = 1;\n', encoding='utf-8')
            manifest = root / 'out' / '.src-hashes'
            script = Path(__file__).with_name('sync_src_mtimes.py')

            subprocess.run([sys.executable, '-B', str(script), 'save',
                            '--manifest', str(manifest), '--root', str(src)], check=True)
            # Simulate fresh git checkout setting all mtimes to a newer timestamp
            newer = OLD_TS + 100000000
            os.utime(same, (newer, newer))
            diff.write_text('int b = 2;\n', encoding='utf-8')
            os.utime(diff, (newer, newer))
            added = src / 'c.c'
            added.write_text('int c = 3;\n', encoding='utf-8')
            os.utime(added, (newer, newer))

            subprocess.run([sys.executable, '-B', str(script), 'apply',
                            '--manifest', str(manifest), '--root', str(src)], check=True)
            self.assertEqual(int(same.stat().st_mtime), OLD_TS)
            self.assertEqual(int(diff.stat().st_mtime), newer)
            self.assertEqual(int(added.stat().st_mtime), newer)


if __name__ == '__main__':
    unittest.main()
