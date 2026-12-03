import unittest
from pathlib import Path

class GatewayStaticSafetyTests(unittest.TestCase):
    def test_gateway_allows_only_staff(self):
        source = (Path(__file__).parent.parent / 'gateway/authsite/proxy.py').read_text()
        self.assertIn('user.is_staff', source)
        self.assertIn('scope[\'type\'] == \'http\'', source)
        self.assertIn("await ws.close(code=1008)", source)

    def test_no_example_ip_in_committed_code(self):
        base = Path(__file__).parent.parent
        files = [p for p in base.rglob('*') if p.is_file() and '.git' not in p.parts]
        for path in files:
            if path.name == 'test_gateway.py':
                continue
            if path.suffix not in ('.md','.py','.sh','.txt','.conf','.template','.html','.gitignore'):
                continue
            text = path.read_text(errors='replace')
            import re
            private_lan = r'\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b'
            self.assertIsNone(re.search(private_lan, text), str(path))

if __name__ == '__main__':
    unittest.main()
