import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('nginx_site', ROOT / 'src/nginx_site.py')
nginx_site = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nginx_site)
SITE = '''# Existing stream upstream remains untouched.
server { listen 80; server_name browser.example; return 301 https://$host$request_uri; }
server {
    listen 127.0.0.1:8443 ssl http2;
    server_name browser.example other.example;
    ssl_certificate /cert.pem;
    location /ws { proxy_pass http://127.0.0.1:18798; }
    location / { return 200 "brace } in a string"; }
}
server { listen 443 ssl; server_name other.example; }
'''


class NginxEditTest(unittest.TestCase):
    def test_selects_only_exact_tls_server_and_is_idempotent(self):
        updated = nginx_site.edit(SITE, 'browser.example')
        self.assertEqual(updated.count(nginx_site.INCLUDE), 1)
        self.assertIn('listen 80; server_name browser.example; return', updated)
        self.assertIn('location /ws { proxy_pass http://127.0.0.1:18798; }', updated)
        self.assertEqual(nginx_site.edit(updated, 'browser.example'), updated)

    def test_remove_preserves_later_unrelated_edits(self):
        updated = nginx_site.edit(SITE, 'browser.example').replace('location /ws', '# new unrelated comment\n    location /ws')
        removed = nginx_site.edit(updated, 'browser.example', remove=True)
        self.assertNotIn(nginx_site.INCLUDE, removed)
        self.assertIn('# new unrelated comment', removed)
        self.assertIn('location /ws', removed)

    def test_rejects_wrong_ambiguous_or_conflicting_server(self):
        for text, domain in [(SITE, 'missing.example'), (SITE, 'other.example'),
                             (SITE.replace('location /ws', 'location ^~ /browser/'), 'browser.example')]:
            with self.subTest(domain=domain), self.assertRaises(ValueError):
                nginx_site.edit(text, domain)


class NginxTransactionTest(unittest.TestCase):
    def run_transaction(self, failure):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'snippets').mkdir()
            (root / 'conf.d').mkdir()
            site = root / 'site.conf'
            site.write_text(SITE)
            snippet = root / 'snippets/remote-browser.conf'
            snippet.write_text('old snippet\n')
            script = r'''
set -Eeuo pipefail
. "$REPO/remote-browser.sh"
STATE_DIR="$TEST_ROOT"
NGINX_DIR="$TEST_ROOT"
NGINX_SITE="$TEST_ROOT/site.conf"
DOMAIN=browser.example
nginx() {
  if [ "$FAIL" = validate ] && [ ! -f "$TEST_ROOT/failed" ]; then
    touch "$TEST_ROOT/failed"; return 1
  fi
}
systemctl() {
  if [ "$FAIL" = reload ] && [ ! -f "$TEST_ROOT/failed" ]; then
    touch "$TEST_ROOT/failed"; return 1
  fi
}
configure_nginx
'''
            result = subprocess.run(['bash', '-c', script], env={
                **os.environ, 'REPO': str(ROOT), 'TEST_ROOT': tmp, 'FAIL': failure,
            }, capture_output=True, text=True, timeout=10)
            if failure:
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(site.read_text(), SITE)
                self.assertEqual(snippet.read_text(), 'old snippet\n')
                self.assertFalse((root / 'conf.d/remote-browser-map.conf').exists())
            else:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(nginx_site.INCLUDE, site.read_text())
                self.assertIn('auth_basic', snippet.read_text())

    def test_success(self):
        self.run_transaction('')

    def test_validation_and_reload_failure_restore_all_files(self):
        for failure in ('validate', 'reload'):
            with self.subTest(failure=failure):
                self.run_transaction(failure)
