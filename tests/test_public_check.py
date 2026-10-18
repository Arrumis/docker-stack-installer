"""認証付き検査の401と、認証なし検査の401を区別する。"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]

class PublicCheckTest(unittest.TestCase):
    def test_authentication_failure_is_not_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp)
            proxy = p / 'infra-reverse-proxy'
            proxy.mkdir()
            (proxy / '.env.local').write_text('DOMAIN=example.test\n')
            fake = p / 'curl'
            fake.write_text('''#!/usr/bin/env bash
set -euo pipefail
url="${!#}"
if [[ "$*" == *"--config -"* ]]; then cat >/dev/null; fi
case "$url" in
  *munin.*|*traefik.*|*mirakurun.*|*epgrec.*|*epgstation.*)
    if [[ "$*" == *"--config -"* ]]; then printf '%s' "${MOCK_AUTH_STATUS:-200}"; else printf '401'; fi ;;
  *) printf '200' ;;
esac
''')
            fake.chmod(0o755)
            env = dict(os.environ, STACK_ROOT=str(p), STACK_ENV_FILE=str(p/'none'), UNIFIED_ENV_FILE=str(p/'none'), PATH=str(p)+os.pathsep+os.environ['PATH'])
            env.pop('PUBLIC_CHECK_BASIC_AUTH_USER', None)
            env.pop('PUBLIC_CHECK_BASIC_AUTH_PASSWORD', None)
            args = ['bash', str(ROOT/'scripts/check-public-urls.sh')]
            result = subprocess.run(args, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
            env.update(PUBLIC_CHECK_BASIC_AUTH_USER='test', PUBLIC_CHECK_BASIC_AUTH_PASSWORD='test-password', MOCK_AUTH_STATUS='200')
            result = subprocess.run(args, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0)
            self.assertNotIn('test-password', result.stdout+result.stderr)
            env['MOCK_AUTH_STATUS'] = '401'
            result = subprocess.run(args, env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)

if __name__ == '__main__':
    unittest.main()
