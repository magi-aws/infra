"""The server updates itself from the live branch, and goes back when a version does not start."""
import http.server
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'systemd/release.sh'
BUILD = 'mkdir -p dist dist-admin; cp version dist/index.html; cp version dist-admin/index.html; ! grep -q broken version'


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = root = Path(folder.name)
        live = self.live = root / 'live/app/frontend/dist/index.html'

        class App(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(503 if 'crash' in live.read_text() else 200)
                self.end_headers()

            def log_message(self, *_):
                pass
        server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), App)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        (root / 'bin').mkdir()
        (root / 'bin/npm').write_text('#!/bin/sh\n' + BUILD + '\n')
        (root / 'bin/npm').chmod(0o755)
        self.env = {**os.environ, 'HOME': str(root), 'PATH': f'{root}/bin:' + os.environ['PATH'], 'MAGI_LIVE': f'{root}/live',
                    'MAGI_RELEASE_DIR': f'{root}/release', 'MAGI_SOURCE': f'{root}/github', 'MAGI_POLL': '0.01',
                    'MAGI_RESTART': f'touch {root}/restarted', 'MAGI_HEALTH': f'http://127.0.0.1:{server.server_port}/'}
        for repo in ('app', 'multi-agent-system'):
            path = root / 'github' / (repo + '.git')
            (path / 'frontend').mkdir(parents=True)
            self.git(path, 'init', '-q', '-b', 'main')
            self.commit(repo, 'one', release=False)
            self.git(root, 'clone', '-q', str(path), f'live/{repo}')
        (root / 'live/app/frontend/node_modules').mkdir()
        (root / 'live/app/.git/info/exclude').write_text('node_modules\ndist*\n')
        for name in ('dist', 'dist-admin'):
            (root / 'live/app/frontend' / name).mkdir()
            (root / 'live/app/frontend' / name / 'index.html').write_text('one')

    def git(self, path, *args):
        return subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.com', *args],
                              cwd=path, check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, repo, version, release=True, name='frontend/version'):
        path = self.root / 'github' / (repo + '.git')
        (path / name).parent.mkdir(exist_ok=True)
        (path / name).write_text(version)
        self.git(path, 'add', '-A')
        self.git(path, 'commit', '-qm', version)
        if release:
            self.git(path, 'branch', '-f', 'live')

    def release(self):
        (self.root / 'restarted').unlink(missing_ok=True)
        done = subprocess.run([SCRIPT], env=self.env, capture_output=True, text=True, timeout=30)
        return done.returncode, (self.root / 'restarted').exists(), self.live.read_text(), done.stderr

    def head(self, repo='app'):
        return self.git(self.root / 'live' / repo, 'log', '-1', '--format=%s')

    def test_follows_live_only(self):
        self.commit('app', 'two', release=False)
        self.assertEqual((0, False, 'one'), self.release()[:3])
        self.commit('app', 'three')
        self.commit('multi-agent-system', 'engine')
        mounted = self.live.parent.stat().st_ino
        self.assertEqual((0, True, 'three'), self.release()[:3])
        self.assertEqual(('three', 'engine'), (self.head(), self.head('multi-agent-system')))
        self.assertEqual(mounted, self.live.parent.stat().st_ino)
        self.assertEqual((0, False, 'three'), self.release()[:3])

    def test_goes_back_once_and_accepts_the_fix(self):
        self.commit('app', 'crash')
        code, restarted, page, error = self.release()
        self.assertEqual((1, True, 'one', 'one'), (code, restarted, page, self.head()))
        self.assertIn('previous version is running again', error)
        self.assertEqual((0, False, 'one'), self.release()[:3])
        self.commit('app', 'fixed')
        self.assertEqual((0, True, 'fixed'), self.release()[:3])

    def test_broken_build_packages_and_local_edits_change_nothing(self):
        self.commit('app', 'broken')
        self.assertEqual((1, False, 'one'), self.release()[:3])
        self.commit('app', '{}', name='frontend/package-lock.json')
        self.assertEqual((1, False, 'one'), self.release()[:3])
        (self.root / 'live/app/frontend/version').write_text('edited')
        self.commit('app', 'again')
        code, restarted, page, error = self.release()
        self.assertEqual((1, False, 'one'), (code, restarted, page))
        self.assertIn('local changes', error)
        self.assertEqual('one', self.head())


if __name__ == '__main__':
    unittest.main()
