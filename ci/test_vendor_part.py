"""Run with python -B ci/test_vendor_part.py."""
from pathlib import Path
import tempfile
import unittest
from vendor_part import assign_shards, target_weight


class VendorPartTests(unittest.TestCase):
    def test_weighted_sharding_covers_all_targets_balanced(self):
        plan = [
            ('camera', 'v/cam', 'camera', 120),
            ('wlan', 'v/wlan', 'wlan', 100),
            ('audio', 'v/aud', 'audio', 60),
            ('video', 'v/vid', 'video', 50),
            ('m1', 'v/m1', 'm1', 10),
            ('m2', 'v/m2', 'm2', 10),
            ('m3', 'v/m3', 'm3', 5),
            ('m4', 'v/m4', 'm4', 5),
        ]
        buckets = assign_shards(plan, 4)
        self.assertEqual(len(buckets), 4)
        flat = [item[0] for b in buckets for item in b]
        self.assertEqual(sorted(flat), sorted(item[0] for item in plan))
        loads = [sum(item[3] for item in b) for b in buckets]
        self.assertLessEqual(max(loads) - min(loads), 70)
        # Deterministic across runs
        self.assertEqual(buckets, assign_shards(list(reversed(plan)), 4))

    def test_weight_counts_objects_in_kbuild(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            pkg = root / 'vendor/foo'
            pkg.mkdir(parents=True)
            (pkg / 'Kbuild.bar').write_text('bar-y := a.o b.o sub/c.o\n', encoding='utf-8')
            self.assertEqual(target_weight(root, 'vendor/foo', 'bar'), 3)
            self.assertEqual(target_weight(root, 'vendor/foo', 'missing'), 1)


if __name__ == '__main__':
    unittest.main()
