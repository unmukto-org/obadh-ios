import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'generate-acknowledgements.py'
SPEC = importlib.util.spec_from_file_location('acknowledgements', SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class AcknowledgementsTests(unittest.TestCase):
    def test_committed_outputs_are_up_to_date(self):
        result = subprocess.run([sys.executable, str(SCRIPT), '--check'], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_only_linked_crates_are_listed(self):
        config = json.loads(MODULE.CONFIG.read_text(encoding='utf-8'))
        bridge = config['bridge']
        names = {package['name'] for package in
                 MODULE.linked_crates(MODULE.ROOT / bridge['manifest'], bridge['platforms']).values()}
        self.assertIn('obadh_engine', names)
        self.assertIn('serde', names)
        # Proc macros and build dependencies run on the build machine; they are not linked.
        for host_only in ('serde_derive', 'syn', 'quote', 'proc-macro2', 'version_check'):
            self.assertNotIn(host_only, names)

    def test_identical_texts_are_stored_once(self):
        resource = MODULE.ROOT / json.loads(MODULE.CONFIG.read_text(encoding='utf-8'))['resource']
        texts = json.loads(resource.read_text(encoding='utf-8'))['texts']
        keys = [' '.join(text.split()) for text in texts]
        self.assertEqual(len(keys), len(set(keys)))


if __name__ == '__main__':
    unittest.main()
