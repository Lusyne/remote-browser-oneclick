#!/usr/bin/env bash
# Run ONLY inside a disposable Linux container. Never on a VPS host.
set -Eeuo pipefail
[ -f /.dockerenv ] || { echo 'This smoke test requires a disposable Docker container' >&2; exit 1; }
umask 077
repo="${1:-/repo}"
mkdir -p /home/remote-browser/firefox-profile /etc/nginx
echo keep-profile >/home/remote-browser/firefox-profile/sentinel
echo keep-nginx >/etc/nginx/sentinel
bash "$repo/install.sh" --local
bash "$repo/install.sh" --local
cmp "$repo/remote-browser.sh" /opt/remote-browser/sh/remote-browser.sh
test "$(cat /home/remote-browser/firefox-profile/sentinel)" = keep-profile
test "$(cat /etc/nginx/sentinel)" = keep-nginx
test ! -e /opt/remote-browser/sh/.git
test ! -e /opt/remote-browser/sh/tests
/usr/local/bin/remote-browser help

# Exercise private download without network or a real token.
mkdir -p /tmp/fakebin
cat >/tmp/fakebin/curl <<'PY'
#!/usr/bin/env python3
import os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
header = args[args.index('--header') + 1]
assert header.startswith('@')
assert 'test-token' not in ' '.join(args)
assert Path(header[1:]).read_text() == 'Authorization: Bearer test-token\n'
shutil.copyfile(os.environ['FIXTURE'], args[args.index('-o') + 1])
PY
chmod +x /tmp/fakebin/curl
tar -czf /tmp/safe.tar.gz --transform='s,^,package/,' -C "$repo" install.sh remote-browser.sh README.md src templates
PATH="/tmp/fakebin:$PATH" GH_TOKEN=test-token FIXTURE=/tmp/safe.tar.gz bash "$repo/install.sh"
cmp "$repo/remote-browser.sh" /opt/remote-browser/sh/remote-browser.sh
test -z "$(find /opt/remote-browser -name headers -print)"
python3 - <<'PY'
import tarfile
with tarfile.open('/tmp/unsafe.tar.gz', 'w:gz') as archive:
    entry = tarfile.TarInfo('package/escape')
    entry.type = tarfile.SYMTYPE
    entry.linkname = '/etc/shadow'
    archive.addfile(entry)
PY
if PATH="/tmp/fakebin:$PATH" GH_TOKEN=test-token FIXTURE=/tmp/unsafe.tar.gz bash "$repo/install.sh"; then
  echo 'Unsafe archive was accepted' >&2; exit 1
fi
cmp "$repo/remote-browser.sh" /opt/remote-browser/sh/remote-browser.sh
echo INSTALL_SMOKE_PASS
