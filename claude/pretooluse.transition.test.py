"""The guard keeps working on the way to the one entry and on the way back.

The installed hook files are links into the dotfiles checkout, and the home folder
gets pretooluse.py only when `dotfm apply` links it; settings.json changes in a
separate step. So four mixes of tree, links and settings occur, and none of them
may leave a session without a guard or refuse every command:

    old settings, new tree, no link to pretooluse.py   (the checkout moved first)
    new settings, new tree, no link to pretooluse.py   (settings merged before apply)
    new settings, old tree, dangling link              (the change reverted or checked out away)
    new settings, new tree, linked                     (done)

and a guard that cannot run at all (no python, a broken entry, a check that
raises) refuses the command instead of passing it.

Run: python claude/pretooluse.transition.test.py
"""
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
BASH = None
for candidate in (shutil.which('bash'),):
    BASH = candidate
OLD_NAMES = ['check-attribution.sh', 'check-machine-guards.sh', 'check-gpg-cache.sh',
             'check-gpg-clearsign.pl', 'judge-command.sh']
OLD_SETTINGS = ['bash ~/.claude/check-attribution.sh', 'bash ~/.claude/check-machine-guards.sh',
                'bash ~/.claude/check-gpg-cache.sh', 'perl ~/.claude/check-gpg-clearsign.pl',
                '"$(command -v python || command -v python3)" ~/.claude/check-gh-body.py',
                'bash ~/.claude/judge-command.sh']
NEW_SETTINGS = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))['hooks']['PreToolUse']
REFUSED = {'tool_input': {'command': 'git commit -m "x\n\nClaude-Session: https://claude.ai/code/session_01ABC"'}}
FINE = {'tool_input': {'command': 'ls -la'}}


def link(target, name):
    try:
        os.symlink(target, name)
    except OSError as error:
        raise unittest.SkipTest(f'cannot make a symlink here: {error}')


class Transition(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.base, True)
        self.home = self.base / 'home'
        (self.home / '.claude').mkdir(parents=True)

    def new_tree(self):
        tree = self.base / 'new-tree'
        shutil.copytree(HERE, tree, ignore=shutil.ignore_patterns('__pycache__', '*.test.*'))
        return tree

    def old_tree(self):
        tree = self.base / 'old-tree'
        tree.mkdir()
        for name in OLD_NAMES:
            shutil.copy(HERE / 'legacy-checks' / name, tree / name)
        shutil.copy(HERE / 'check-gh-body.py', tree / 'check-gh-body.py')
        return tree

    def install(self, tree, entry_link):
        for name in OLD_NAMES + ['check-gh-body.py']:
            link(tree / name, self.home / '.claude' / name)
        if entry_link:
            link(tree / 'pretooluse.py', self.home / '.claude' / 'pretooluse.py')

    def run_command(self, command, payload, path=None):
        env = dict(os.environ, HOME=str(self.home), USERPROFILE=str(self.home))
        if path is not None:
            env['PATH'] = path
        return subprocess.run([BASH, '-c', command], input=json.dumps(payload).encode(),
                              capture_output=True, env=env, timeout=60)

    def assert_guard_holds(self, commands):
        """Each command refuses a command with an attribution line, in the old words or the entry's."""
        for command in commands:
            with self.subTest(command=command[:60]):
                refused = self.run_command(command, REFUSED)
                self.assertEqual(refused.returncode, 0, refused.stderr)
                if 'check-attribution' in command or 'pretooluse' in command:
                    self.assertIn(b'permissionDecision":"deny"', refused.stdout.replace(b' ', b''))
                fine = self.run_command(command, FINE)
                self.assertEqual((fine.returncode, fine.stdout.strip()), (0, b''), fine.stderr)

    def assert_refused(self, done, words, hook_command=False):
        """The command was refused with the words of the check that was meant to refuse it. The hook command may
        instead refuse with its own message (a step that could not run or finish, as under heavy load); the
        message names no check, so that case shows only that something refused."""
        if done.returncode == 0 and b'deny' in done.stdout and words in done.stdout:
            return
        own = hook_command and done.returncode == 2 and (b'could not run' in done.stderr or b'ran out' in done.stderr)
        self.assertTrue(own, f'not refused by {words!r}: exit {done.returncode}; stdout {done.stdout!r}; stderr {done.stderr!r}')

    def path_with_broken_jq(self):
        """PATH with a jq in front that fails, as a missing or damaged one does."""
        stub = self.base / 'broken-jq'
        stub.mkdir(exist_ok=True)
        (stub / 'jq').write_text('#!/bin/sh\nexit 3\n')
        (stub / 'jq').chmod(0o755)
        return str(stub.as_posix()) + os.pathsep + os.environ['PATH']

    def settings_commands(self):
        return [hook['command'] for group in NEW_SETTINGS for hook in group['hooks']]

    def test_old_settings_new_tree_before_apply(self):
        self.install(self.new_tree(), entry_link=False)
        self.assert_guard_holds(OLD_SETTINGS[:1])
        for command in OLD_SETTINGS:  # none may refuse a harmless command
            with self.subTest(command=command[:60]):
                self.assertEqual(self.run_command(command, FINE).returncode, 0)
        clearsign = self.run_command(OLD_SETTINGS[3], {'tool_input': {'command': 'gpg --clearsign'}})
        self.assertIn(b'deny', clearsign.stdout)

    def test_new_settings_new_tree_before_apply(self):
        self.install(self.new_tree(), entry_link=False)
        self.assert_guard_holds(self.settings_commands())

    def test_new_settings_old_tree(self):
        self.install(self.old_tree(), entry_link=True)  # the entry link dangles
        self.assertFalse((self.home / '.claude' / 'pretooluse.py').exists())
        self.assert_guard_holds(self.settings_commands())

    def test_new_settings_new_tree_linked(self):
        self.install(self.new_tree(), entry_link=True)
        self.assert_guard_holds(self.settings_commands())

    def test_a_missing_japanese_body_script_refuses_in_the_fallback(self):
        self.install(self.new_tree(), entry_link=False)  # the entry is absent, so the old checks run
        (self.home / '.claude' / 'check-gh-body.py').unlink()
        for command in self.settings_commands():
            with self.subTest(command=command[:20]):
                done = self.run_command(command, FINE)
                self.assertEqual(done.returncode, 2, done.stderr)
                self.assertIn(b'check-gh-body.py is missing', done.stderr)
                self.assertIn(b'Retry the same command once', done.stderr)

    def test_when_nothing_can_run_the_command_is_refused(self):
        self.install(self.new_tree(), entry_link=True)
        refused = self.run_command(self.settings_commands()[0], FINE, path='')
        self.assertEqual(refused.returncode, 2)
        self.assertIn(b'refused', refused.stderr)

    def test_a_broken_entry_falls_back_to_the_old_checks(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')
        self.install(tree, entry_link=True)
        self.assert_guard_holds(self.settings_commands())  # the one-entry command
        self.assert_guard_holds(OLD_SETTINGS[:1])  # an old name: python exits 1, the old body answers

    def test_an_empty_entry_file_does_not_let_everything_pass(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('')
        self.install(tree, entry_link=True)
        self.assert_guard_holds(self.settings_commands())

    def test_an_entry_that_does_nothing_does_not_let_everything_pass(self):
        sources = {'a newline': '\n', 'a byte order mark': '\ufeff', 'spaces': '   ',
                   'cut short': 'import sys\n', 'only stderr': 'import sys\nsys.stderr.write("x")\n'}
        home = self.home / '.claude'
        triggers = (('check-attribution.sh', REFUSED), ('check-machine-guards.sh', {'tool_input': {'command': 'start zebar'}}))
        for label, source in sources.items():
            shutil.rmtree(self.base / 'new-tree', True)
            for old in home.iterdir():
                old.unlink()
            tree = self.new_tree()
            (tree / 'pretooluse.py').write_text(source, encoding='utf-8')
            self.install(tree, entry_link=True)
            for name, payload in triggers:
                with self.subTest(entry=label, shim=name):
                    done = self.run_command(f'bash "{home.as_posix()}/{name}"', payload)
                    self.assertIn(b'deny', done.stdout, (done.returncode, done.stderr))  # the old body answers
            with self.subTest(entry=label, shim='the hook command'):
                done = self.run_command(self.settings_commands()[0], REFUSED)
                self.assert_refused(done, b'Attribution trailer', hook_command=True)

    def test_a_slow_mandatory_check_within_the_total_limit_does_not_refuse(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('')
        (tree / 'check-machine-guards.sh').unlink()
        (tree / 'check-machine-guards.sh').write_text('sleep 10\n', newline='\n')
        self.install(tree, entry_link=True)
        done = self.run_command(self.settings_commands()[0], FINE)
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_an_empty_input_is_refused_not_passed(self):
        self.install(self.new_tree(), entry_link=True)
        env = dict(os.environ, HOME=str(self.home), USERPROFILE=str(self.home))
        done = subprocess.run([BASH, '-c', self.settings_commands()[0]], input=b'', capture_output=True, env=env,
                              timeout=60)
        self.assertEqual(done.returncode, 2, done.stdout)
        self.assertIn(b'Retry the same command once', done.stderr)

    BASH_SHIMS = ('check-attribution.sh', 'check-machine-guards.sh', 'check-gpg-cache.sh', 'judge-command.sh')

    def test_every_shim_falls_back_when_the_entry_finishes_badly(self):
        triggers = (('check-attribution.sh', REFUSED, b'Attribution trailer'),
                    ('check-machine-guards.sh', {'tool_input': {'command': 'start zebar'}}, b'GUI apps must not be launched'),
                    ('check-gpg-clearsign.pl', {'tool_input': {'command': 'gpg --clearsign'}}, b'git unlock'))
        entries = {'the marker and then a failure': 'import sys\nsys.stdout.buffer.write(b"pretooluse-ran\\n")\nsys.exit(1)\n',
                   'no marker': 'print("hello")\n', 'a longer first line': 'print("pretooluse-ranX")\n'}
        home = self.home / '.claude'
        for label, source in entries.items():
            shutil.rmtree(self.base / 'new-tree', True)
            for old in home.iterdir():
                old.unlink()
            tree = self.new_tree()
            (tree / 'pretooluse.py').write_text(source, encoding='utf-8')
            self.install(tree, entry_link=True)
            for name, payload, words in triggers:
                runner = 'perl' if name.endswith('.pl') else 'bash'
                with self.subTest(entry=label, shim=name):
                    done = self.run_command(f'{runner} "{home.as_posix()}/{name}"', payload)
                    self.assert_refused(done, words)
            for name, payload, words in triggers:
                with self.subTest(entry=label, shim='the hook command', check=name):
                    done = self.run_command(self.settings_commands()[0], payload)
                    self.assert_refused(done, words, hook_command=True)

    def test_every_bash_shim_refuses_when_jq_fails_and_an_old_body_would_answer(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')
        self.install(tree, entry_link=True)
        home = self.home / '.claude'
        for name in self.BASH_SHIMS:
            with self.subTest(shim=name):
                done = self.run_command(f'bash "{home.as_posix()}/{name}"', FINE, path=self.path_with_broken_jq())
                self.assertEqual(done.returncode, 2, done.stdout)
                self.assertIn(b'jq', done.stderr)

    def test_the_fallback_runs_the_six_checks_in_order_and_the_first_four_are_mandatory(self):
        # README: "The fallback runs the old checks in this order" (the paragraph on the decision model and the timeouts).
        lines = [line.strip() for line in self.settings_commands()[0].splitlines() if line.strip().startswith('run ')]
        names = [line.split('"$HOME/.claude/')[1].split('"')[0] for line in lines]
        self.assertEqual(names, ['check-attribution.sh', 'check-machine-guards.sh', 'check-gpg-clearsign.pl',
                                 'check-gpg-cache.sh', 'check-gh-body.py', 'judge-command.sh'])
        self.assertEqual([line.endswith(' must') for line in lines], [True] * 4 + [False] * 2)

    def test_a_number_python_refuses_and_jq_reads_does_not_let_a_refusal_pass(self):
        self.install(self.new_tree(), entry_link=True)
        raw = ('{"n":' + '1' * 4301 + ',"tool_input":{"command":"git config --global user.signingkey X"}}').encode()
        env = dict(os.environ, HOME=str(self.home), USERPROFILE=str(self.home))
        done = subprocess.run([BASH, '-c', self.settings_commands()[0]], input=raw, capture_output=True, env=env, timeout=60)
        self.assertIn(b'deny', done.stdout)

    def test_a_shim_gives_what_its_old_body_gave_and_its_exit_status_when_the_entry_cannot(self):
        entries = {'the marker and then a failure': 'import sys\nsys.stdout.buffer.write(b"pretooluse-ran\\n")\nsys.exit(1)\n',
                   'no marker': 'print("hello")\n'}
        home = self.home / '.claude'
        for label, source in entries.items():
            shutil.rmtree(self.base / 'new-tree', True)
            for old in home.iterdir():
                old.unlink()
            tree = self.new_tree()
            (tree / 'pretooluse.py').write_text(source, encoding='utf-8')
            for name in self.BASH_SHIMS:
                (tree / 'legacy-checks' / name).write_text('#!/usr/bin/env bash\ncat >/dev/null\necho OLD-BODY-SAID-THIS\nexit 5\n')
            (tree / 'legacy-checks' / 'check-gpg-clearsign.pl').write_text(
                'print "OLD-BODY-SAID-THIS\\n"; exit 5;\n')
            self.install(tree, entry_link=True)
            for name in self.BASH_SHIMS + ('check-gpg-clearsign.pl',):
                runner = 'perl' if name.endswith('.pl') else 'bash'
                with self.subTest(entry=label, shim=name):
                    done = self.run_command(f'{runner} "{home.as_posix()}/{name}"', FINE)
                    self.assertIn(b'OLD-BODY-SAID-THIS', done.stdout)
                    self.assertEqual(done.returncode, 5)

    def test_the_fallback_prints_what_an_optional_check_said(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')
        (tree / 'legacy-checks' / 'judge-command.sh').write_text('#!/usr/bin/env bash\ncat >/dev/null\necho JUDGE-VERDICT\n')
        self.install(tree, entry_link=True)
        done = self.run_command(self.settings_commands()[0], FINE)
        self.assertIn(b'JUDGE-VERDICT', done.stdout)

    def test_a_check_that_hangs_in_the_fallback_ends_in_a_refusal(self):
        if subprocess.run([BASH, '-c', 'command -v timeout'], capture_output=True).returncode != 0:
            self.skipTest('no timeout command here')
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')
        (tree / 'legacy-checks' / 'check-attribution.sh').write_text('#!/usr/bin/env bash\nsleep 60\n')
        self.install(tree, entry_link=True)
        started = __import__('time').monotonic()
        done = self.run_command(self.settings_commands()[0], FINE)
        self.assertEqual(done.returncode, 2)
        self.assertLess(__import__('time').monotonic() - started, 30)  # before the harness's own limit

    def test_the_two_hook_commands_are_the_same(self):
        self.assertEqual(len(set(self.settings_commands())), 1)

    def test_a_missing_jq_does_not_matter_while_the_entry_can_be_found(self):
        self.install(self.new_tree(), entry_link=False)  # the settings are merged, the link is not made yet
        path = self.path_with_broken_jq()
        fine = self.run_command(self.settings_commands()[0], FINE, path=path)
        self.assertEqual((fine.returncode, fine.stdout.strip()), (0, b''), fine.stderr)
        refused = self.run_command(self.settings_commands()[0], REFUSED, path=path)
        self.assertIn(b'deny', refused.stdout)

    def test_a_mandatory_check_that_prints_and_then_fails_refuses(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')  # so the old names run
        (tree / 'check-attribution.sh').write_text('#!/usr/bin/env bash\necho "warning: x"\nexit 1\n')
        self.install(tree, entry_link=True)
        for text in ('ls -la', 'git commit -m "Claude-Session: x"'):
            with self.subTest(command=text):
                done = self.run_command(self.settings_commands()[0], {'tool_input': {'command': text}})
                self.assertEqual(done.returncode, 2, done.stdout)

    def test_the_old_names_are_not_trusted_when_jq_is_missing(self):
        tree = self.new_tree()
        (tree / 'pretooluse.py').write_text('def broken(:\n')  # so the old names run
        self.install(tree, entry_link=True)
        path = self.path_with_broken_jq()
        done = self.run_command(self.settings_commands()[0], REFUSED, path=path)
        self.assertEqual(done.returncode, 2, done.stdout)
        self.assertIn(b'jq', done.stderr)

    def test_copies_of_the_shims_without_the_entry_refuse_and_do_not_pass(self):
        for name in OLD_NAMES + ['check-gh-body.py']:
            shutil.copy(HERE / name, self.home / '.claude' / name)
        refused = self.run_command(self.settings_commands()[0], REFUSED)
        self.assertEqual(refused.returncode, 2, refused.stdout)

    def test_an_old_name_with_nothing_beside_it_refuses(self):
        lone = self.base / 'lone'
        lone.mkdir()
        shutil.copy(HERE / 'check-attribution.sh', lone / 'check-attribution.sh')
        done = self.run_command(f'bash "{lone.as_posix()}/check-attribution.sh"', FINE)
        self.assertEqual(done.returncode, 2)

    def test_a_check_that_raises_refuses_in_the_entry(self):
        spec = __import__('importlib.util').util.spec_from_file_location('pt', HERE / 'pretooluse.py')
        module = __import__('importlib.util').util.module_from_spec(spec)
        spec.loader.exec_module(module)

        def broken(payload):
            raise RuntimeError('boom')
        module.CHECKS['attribution'] = broken
        stdin, stdout = sys.stdin, sys.stdout
        sys.stdin = type('S', (), {'buffer': io.BytesIO(json.dumps(FINE).encode())})()
        sys.stdout = type('S', (), {'buffer': io.BytesIO()})()
        try:
            module.main([])
            out = sys.stdout.buffer.getvalue()
        finally:
            sys.stdin, sys.stdout = stdin, stdout
        self.assertIn(b'"permissionDecision":"deny"', out)
        self.assertIn(b'boom', out)


if __name__ == '__main__':
    unittest.main()
