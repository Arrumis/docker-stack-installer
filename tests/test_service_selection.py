"""サービス選択とホスト固有の Compose 設定を検査する。"""

import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ServiceSelectionTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.stack = Path(tmp.name)
        self.stack_env = self.stack / 'stack.env'
        self.stack_env.write_text(f'STACK_ROOT={self.stack}\n')
        self.env = {
            'PATH': os.environ['PATH'],
            'HOME': os.environ['HOME'],
            'STACK_ENV_FILE': str(self.stack_env),
            'UNIFIED_ENV_FILE': '/dev/null',
        }

    def run_script(self, script, *args):
        return subprocess.run(
            ['bash', f'scripts/{script}', *args], cwd=ROOT, env=self.env,
            capture_output=True, text=True, check=False,
        )

    def test_default_and_explicit_service_selection(self):
        result = self.run_script('run-full-stack.sh', '--plan')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('app-wordpress', result.stdout)
        for excluded in ('app-ttrss', 'app-openvpn', 'infra-cloudflared', 'app-tanaban', 'app-imagegen', 'app-recorded-samba'):
            self.assertNotIn(excluded, result.stdout)

        result = self.run_script('run-full-stack.sh', '--plan', 'app-ttrss')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('app-ttrss', result.stdout)
        self.assertNotIn('app-wordpress', result.stdout)

        result = self.run_script('run-full-stack.sh', '--plan', 'app-typo')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('不明なサービス名: app-typo', result.stderr)

    def test_unselected_ttrss_is_not_initialized(self):
        self.stack_env.write_text(f'STACK_ROOT={self.stack}\nSERVICES="app-wordpress app-ttrss"\n')
        wordpress = self.stack / 'app-wordpress'
        (wordpress / 'scripts').mkdir(parents=True)
        (wordpress / 'scripts' / 'init-secrets.py').write_text('pass\n')
        self.assertEqual(self.run_script(
            'configure-default-envs.sh', '--domain', 'example.test', '--excluded-services', 'app-ttrss',
        ).returncode, 0)
        self.assertFalse((self.stack / 'app-ttrss').exists())
        self.assertTrue((wordpress / '.env.local').is_file())

        result = self.run_script(
            'configure-default-envs.sh', '--domain', 'example.test', '--excluded-services', '',
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('app-ttrss', result.stderr)
        self.assertIn("EXCLUDED_SERVICES=''", self.stack_env.read_text())

    def test_local_service_uses_existing_compose(self):
        result = self.run_script('bootstrap-repos.sh', 'app-recorded-samba')
        self.assertNotEqual(result.returncode, 0)
        service = self.stack / 'app-recorded-samba'
        service.mkdir()
        (service / 'compose.yaml').touch()
        result = self.run_script('bootstrap-repos.sh', 'app-recorded-samba')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('ローカル配置を使用: app-recorded-samba', result.stdout)
        self.assertFalse((service / '.git').exists())

    def test_local_compose_override_is_loaded(self):
        service = self.stack / 'app-tategaki'
        service.mkdir()
        override = service / 'compose.override.yaml'
        override.touch()
        result = subprocess.run(
            ['bash', '-c', 'source scripts/common.sh; service_compose_args app-tategaki'],
            cwd=ROOT, env=self.env, capture_output=True, text=True, check=True,
        )
        self.assertEqual(result.stdout.splitlines(), [
            '-f', str(service / 'compose.yaml'), '-f', str(override),
        ])


if __name__ == '__main__':
    unittest.main()
