#!/usr/bin/env python3
"""verify-changed selection, ordering and failure contracts in a synthetic repository."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / 'Config/nix/scripts/verification/verify-changed'
RULES = '''# rules
\\.md$\tquick
^src/\tcheap slow
^src/\tbrowser
^e2e/.*\\.spec\\.ts$\tchanged-e2e-specs
^tools/\tslow tooling:one tooling:two
# Nothing reads this.
^LICENSE$\t-
'''
COMMANDS = ('cheap', 'slow', 'verify-tooling', 'e2e')


class VerifyChangedTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='bepis-verify-changed-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name) / 'repo'
        self.root.mkdir()
        self.log = Path(temporary.name) / 'log'
        tools = Path(temporary.name) / 'tools'
        for name in COMMANDS:
            self.put(tools / name, f'#!/usr/bin/env bash\necho "{name} $* shards=${{E2E_SHARDS:-}}" >> "{self.log}"\n[ "${{FAIL:-}}" != {name} ]\n').chmod(0o755)
        self.put(tools / 'verification/quick-checks', f'echo quick >> "{self.log}"\n[ "${{FAIL:-}}" != quick ]\n')
        self.env = dict(os.environ, PATH=f'{tools}:{os.environ["PATH"]}', BEPIS_SCRIPTS_ROOT=str(tools),
                        GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_SYSTEM='/dev/null',
                        GIT_AUTHOR_NAME='t', GIT_AUTHOR_EMAIL='t@t', GIT_COMMITTER_NAME='t', GIT_COMMITTER_EMAIL='t@t')
        for name in ('E2E_SHARDS', 'FAIL', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE'):
            self.env.pop(name, None)
        self.git('init', '-q', '-b', 'main')
        self.rules(RULES)
        for path in ('src/a.hs', 'src/b.hs', 'e2e/a.spec.ts', 'e2e/b.spec.ts', 'tools/t', 'README.md', 'LICENSE'):
            self.write(path, 'base\n')
        self.commit()
        self.git('update-ref', 'refs/remotes/origin/staging', 'HEAD')

    def put(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def write(self, path, text='changed\n'):
        return self.put(self.root / path, text)

    def rules(self, text):
        self.write('Config/nix/verify-changed.tsv', text + '^Config/\tquick\n')

    def git(self, *args):
        return subprocess.run(['git', *args], cwd=self.root, env=self.env, check=True, capture_output=True, text=True).stdout

    def commit(self):
        self.git('add', '-A')
        self.git('commit', '-qm', 'x')

    def verify(self, *args, status=0, **env):
        self.log.unlink(missing_ok=True)
        result = subprocess.run(['bash', str(SCRIPT), *args], cwd=self.root, env=dict(self.env, **env),
                                capture_output=True, text=True, timeout=30)
        self.output = result.stdout + result.stderr
        self.assertEqual(result.returncode, status, self.output)
        return [line.strip().removesuffix('shards=').strip() for line in self.log.read_text().splitlines()] if self.log.exists() else []

    def test_nothing_changed_runs_nothing(self):
        self.assertEqual(self.verify(), [])
        self.assertIn('nothing differs', self.output)

    def test_every_kind_of_change_counts(self):
        def committed():
            self.write('src/a.hs')
            self.commit()

        def staged():
            self.write('src/a.hs')
            self.git('add', '-A')

        changes = {
            'committed': committed,
            'staged': staged,
            'unstaged': lambda: self.write('src/a.hs'),
            'untracked': lambda: self.write('src/new file.hs'),
            'deleted': lambda: (self.root / 'src/a.hs').unlink(),
            'moved out': lambda: self.git('mv', 'src/a.hs', 'moved.md'),
        }
        for name, change in changes.items():
            with self.subTest(name):
                change()
                self.assertEqual(self.verify(), ['quick', 'cheap', 'slow'])
                self.git('reset', '-q', '--hard', 'origin/staging')
                self.git('clean', '-qfd')

    def test_base_is_where_the_branch_left_staging(self):
        self.git('switch', '-qc', 'staging')
        self.write('src/theirs.hs')
        self.commit()
        self.git('update-ref', 'refs/remotes/origin/staging', 'HEAD')
        self.git('switch', '-q', 'main')
        self.write('README.md')
        self.assertEqual(self.verify(), ['quick'])
        self.commit()
        self.assertEqual(self.verify('HEAD'), [])
        self.verify('missing-ref', status=64)
        self.git('update-ref', '-d', 'refs/remotes/origin/staging')
        self.verify(status=66)

    def test_checks_run_once_in_row_order_with_fixtures_then_specs_last(self):
        for path in ('src/a.hs', 'tools/t', 'e2e/a.spec.ts', 'e2e/b.spec.ts'):
            self.write(path)
        self.assertEqual(self.verify(), ['quick', 'cheap', 'slow', 'verify-tooling one two',
                                         'e2e e2e/a.spec.ts e2e/b.spec.ts shards=2'])
        self.assertIn('verify-full and verify-tooling', self.output)
        self.assertIn('Browser tests were not run', self.output)

    def test_deleted_spec_is_not_passed_to_the_browser_runner(self):
        (self.root / 'e2e/a.spec.ts').unlink()
        self.assertEqual(self.verify(), ['quick'])

    def test_first_failure_stops_and_names_the_rerun(self):
        self.write('src/a.hs')
        self.assertEqual(self.verify(status=1, FAIL='cheap'), ['quick', 'cheap'])
        self.assertIn('Focused rerun: bash ./bin/in-env cheap', self.output)
        self.assertNotIn('verify-changed: ok', self.output)
        self.assertEqual(self.verify(status=1, FAIL='quick'), ['quick'])

    def test_unmatched_paths_stop_before_any_check(self):
        self.write('src/a.hs')
        self.write('mobile/App.swift')
        self.assertEqual(self.verify(status=1), [])
        self.assertIn('mobile/App.swift', self.output)
        self.verify('--check-manifest')
        self.commit()
        self.verify('--check-manifest', status=1)

    def test_invalid_rules_are_rejected(self):
        for text in ('^x$\t-\n', '^x$\tmissing-check\n', '^x$\n', '^(x$\tcheap\n'):
            with self.subTest(text):
                self.rules(text)
                self.assertEqual(self.verify(status=65), [])

    def test_only_markdown_needs_no_merge_gate(self):
        self.write('README.md')
        self.verify()
        self.assertIn('only Markdown changed', self.output)
        self.write('LICENSE')
        self.verify()
        self.assertIn('Before merging: verify-full', self.output)

    def test_list_runs_nothing(self):
        self.write('src/a.hs')
        self.assertEqual(self.verify('--list'), [])
        self.assertIn('verify-changed: slow', self.output)


if __name__ == '__main__':
    unittest.main()
