import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class LifecycleTest(unittest.TestCase):
    def run_start(self, scenario):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'remote-browser.service').touch()
            (root / 'remote-browser-web.service').touch()
            (root / 'site.conf').write_text('include /etc/nginx/snippets/remote-browser.conf;')
            script = r'''
set -Eeuo pipefail
. "$REPO/remote-browser.sh"
UNIT_DIR="$TEST_ROOT"
need_root() { :; }
load_config() { DOMAIN=browser.example; NGINX_SITE="$TEST_ROOT/site.conf"; }
nginx() { :; }
curl() { :; }
pgrep() { [ "$SCENARIO" != no-browser ]; }
python3() { [ "$SCENARIO" != no-vnc ]; }
sleep() { :; }
systemctl() {
  echo "$*" >>"$TEST_ROOT/events"
  if [ "$*" = 'is-active --quiet remote-browser-web.service' ] && [ "$SCENARIO" = web-down ]; then return 1; fi
}
start_desktop
'''
            result = subprocess.run(['bash', '-c', script], env={
                **os.environ, 'REPO': str(ROOT), 'TEST_ROOT': tmp, 'SCENARIO': scenario,
            }, capture_output=True, text=True, timeout=10)
            return result, (root / 'events').read_text()

    def test_start_requires_desktop_gateway_browser_and_vnc(self):
        result, events = self.run_start('ok')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('https://browser.example/browser/vnc.html', result.stdout)
        self.assertNotIn('stop ', events)
        for scenario in ('web-down', 'no-browser', 'no-vnc'):
            with self.subTest(scenario=scenario):
                result, events = self.run_start(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('stop remote-browser.service', events)
                self.assertIn('stop remote-browser-web.service', events)

    def test_credentials_are_not_rotated_when_present(self):
        with tempfile.TemporaryDirectory() as tmp:
            auth = Path(tmp) / 'remote-browser.htpasswd'
            auth.write_text('existing:hash\n')
            script = '. "$REPO/remote-browser.sh"; NGINX_DIR="$TEST_ROOT"; ensure_credentials'
            result = subprocess.run(['bash', '-c', script], env={
                **os.environ, 'REPO': str(ROOT), 'TEST_ROOT': tmp,
            }, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(auth.read_text(), 'existing:hash\n')

    def test_templates_keep_access_local_and_do_not_autostart(self):
        desktop = (ROOT / 'templates/remote-browser.service').read_text()
        web = (ROOT / 'templates/remote-browser-web.service').read_text()
        sway = (ROOT / 'templates/sway.conf').read_text()
        self.assertNotIn('[Install]', desktop + web)
        self.assertIn('MemoryMax=600M', desktop)
        self.assertIn('User=remote-browser', desktop)
        self.assertIn('127.0.0.1:6080 127.0.0.1:5900', web)
        self.assertIn('wayvnc 127.0.0.1 5900', sway)
        self.assertNotIn('--no-sandbox', sway)
