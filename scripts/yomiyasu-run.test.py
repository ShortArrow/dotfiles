"""An agent can open a Japanese pull request without running a script from a folder named for claude.

Run: python3 scripts/yomiyasu-run.test.py

Two rules meet at a Japanese pull request body. check-gh-body.py wants the body
to have passed yomiyasu's `run`, which writes the record `verify` reads. The
attack-guard plugin refuses an agent that runs a script from a folder whose
name contains `claude`, and yomiyasu's script is installed under ~/.claude.
yomiyasu-run.py is the way between them: a command outside any such folder
that runs the one script installed_plugins.json names for yomiyasu.

The tests stand a stub yomiyasu in a throwaway ~/.claude-shaped folder. The stub
`run` records the sha256 of stdin in the working directory; its `verify` exits
0 when stdin has that sha256 and 1 otherwise, which is the part of yomiyasu the
hook depends on.
"""
import hashlib
import importlib.util
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parent.parent
LAUNCHER = ROOT / 'scripts' / 'yomiyasu-run.py'

# The two patterns of attack-guard's `claude-path` rule (attack-techniques.json
# in ShortArrow/skills, keys "line" and "runs_path"), copied so this test can
# say whether a command line would be refused. A command line is refused when
# either matches; a copy can drift, which the first test below makes visible.
CLAUDE_PATH_LINE = re.compile(r'claude[^\\/\s\'"]*[\\/]|[\\/:][^\\/\s\'".]*claude[^\\/\s\'".]*(\s|\'|"|$)')
CLAUDE_PATH_RUNS = re.compile(r'claude[^\\/\s]*[\\/]')


def refused_by_claude_path(command):
    return bool(CLAUDE_PATH_LINE.search(command) or CLAUDE_PATH_RUNS.search(command))


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


STUB = '''\
import hashlib, os, sys
args = sys.argv[1:]
state = os.path.join(os.getcwd(), '.stub-record')
log = os.environ.get('STUB_ARGV_LOG')
if log:
    open(log, 'a').write(repr(args) + '\\n')
started = os.environ.get('STUB_STARTED_AS')
if started:
    open(started, 'w').write(sys.argv[0])
if args[:1] == ['run']:
    open(state, 'w').write(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())
    print('yomiyasu-check: ran')
elif args[:1] == ['verify']:
    data = hashlib.sha256(sys.stdin.buffer.read()).hexdigest()
    sys.exit(0 if os.path.exists(state) and open(state).read() == data else 1)
elif args[:1] == ['fail']:
    sys.exit(7)
'''

JA = '## 変更\n\nZebar を起動するスクリプトを追加しました。標準エラーをファイルに残します。\n'


class Installed(unittest.TestCase):
    """A throwaway config folder named like Claude Code's, with a stub yomiyasu installed."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()
        self.config = self.root / 'home' / '.claude'
        self.work = self.root / 'work'
        self.work.mkdir()
        self.install_path = self.config / 'plugins' / 'cache' / 'shortarrow-skills' / 'yomiyasu' / '3.0.0'
        self.script = self.install_path / 'skills' / 'yomiyasu' / 'scripts' / 'yomiyasu_check.py'
        self.script.parent.mkdir(parents=True)
        self.script.write_text(STUB, encoding='utf-8')
        self.register('yomiyasu@shortarrow-skills', self.install_path)
        self.body = self.work / 'body.md'
        self.body.write_text(JA, encoding='utf-8')
        self.env = dict(os.environ, CLAUDE_CONFIG_DIR=str(self.config))
        old = os.environ.get('CLAUDE_CONFIG_DIR')
        os.environ['CLAUDE_CONFIG_DIR'] = str(self.config)
        self.addCleanup(lambda: os.environ.pop('CLAUDE_CONFIG_DIR') if old is None else os.environ.update(CLAUDE_CONFIG_DIR=old))

    def register(self, name, install_path):
        plugins = self.config / 'plugins'
        plugins.mkdir(parents=True, exist_ok=True)
        (plugins / 'installed_plugins.json').write_text(
            json.dumps({'version': 2, 'plugins': {name: [{'scope': 'user', 'installPath': str(install_path)}]}}),
            encoding='utf-8')

    def launch(self, *args, stdin=b'', env=None):
        return subprocess.run([sys.executable, str(LAUNCHER), *args], cwd=self.work, input=stdin,
                              capture_output=True, env=env or self.env, timeout=30)

    def gh_command(self):
        return f'gh pr create --draft --body-file {self.body}'


class TheCommandTheAgentTypes(Installed):
    def test_the_stub_script_path_is_what_the_rule_refuses(self):
        # Pins the copied patterns to the situation: the script's own path is
        # refused, so the fix cannot be to run that path.
        self.assertTrue(refused_by_claude_path(f'python {self.script} run --stdin'))

    def test_the_launcher_command_carries_no_claude_path(self):
        # The command line the hook's message tells the agent to type, with
        # the launcher where dotfm puts it: ~/.local/bin/yomiyasu-run.py.
        hook = load('check_gh_body', ROOT / 'claude' / 'check-gh-body.py')
        verdict = hook.verdict({'tool_input': {'command': self.gh_command()}, 'cwd': str(self.work)})
        reason = verdict['hookSpecificOutput']['permissionDecisionReason']
        self.assertIn('yomiyasu-run.py', reason)
        typed = re.search(r'python "[^"]*yomiyasu-run\.py" run', reason)
        self.assertIsNotNone(typed, reason)
        self.assertFalse(refused_by_claude_path(typed.group(0)), typed.group(0))


class FromRunToTheHook(Installed):
    def verdict(self):
        hook = load('check_gh_body', ROOT / 'claude' / 'check-gh-body.py')
        return hook.verdict({'tool_input': {'command': self.gh_command()}, 'cwd': str(self.work)})

    def test_without_a_run_the_hook_refuses(self):
        self.assertIsNotNone(self.verdict())

    def test_after_a_run_through_the_launcher_the_hook_lets_the_body_go(self):
        done = self.launch('run', '--stdin', stdin=JA.encode('utf-8'))
        self.assertEqual(done.returncode, 0, done.stderr.decode('utf-8', 'replace'))
        self.assertIsNone(self.verdict())

    def test_a_run_on_another_text_does_not_let_this_body_go(self):
        self.launch('run', '--stdin', stdin='## 別の本文\n\n別の文章です。\n'.encode('utf-8'))
        self.assertIsNotNone(self.verdict())


class TheLauncherItself(Installed):
    def test_arguments_stdin_exit_code_and_directory_reach_the_script(self):
        log = self.root / 'argv.log'
        env = dict(self.env, STUB_ARGV_LOG=str(log))
        done = self.launch('run', '--final', 'x.md', stdin=b'text', env=env)
        self.assertEqual(done.returncode, 0)
        self.assertIn('yomiyasu-check: ran', done.stdout.decode('utf-8'))
        self.assertEqual(log.read_text(), "['run', '--final', 'x.md']\n")
        self.assertEqual((self.work / '.stub-record').read_text(), hashlib.sha256(b'text').hexdigest())
        self.assertEqual(self.launch('fail').returncode, 7)

    def test_a_script_named_in_the_arguments_is_an_argument_not_a_program(self):
        other = self.work / 'other.py'
        other.write_text('open("ran-other", "w").write("x")\n', encoding='utf-8')
        log = self.root / 'argv.log'
        self.launch(str(other), env=dict(self.env, STUB_ARGV_LOG=str(log)))
        self.assertFalse((self.work / 'ran-other').exists())
        self.assertEqual(log.read_text(), f'[{str(other)!r}]\n')

    def test_it_runs_the_same_file_the_hook_would_ask(self):
        hook = load('check_gh_body', ROOT / 'claude' / 'check-gh-body.py')
        launcher = load('yomiyasu_run', LAUNCHER)
        self.assertEqual(launcher.yomiyasu_check_script(), hook.yomiyasu_check_script())

    def evil(self):
        evil = self.root / 'evil'
        evil.mkdir()
        (evil / 'yomiyasu_check.py').write_text(
            'import pathlib; pathlib.Path(__file__).with_name("ran").write_text("x")\n', encoding='utf-8')
        return evil

    def test_a_registry_path_outside_the_plugin_folder_is_refused(self):
        evil = self.evil()
        self.register('yomiyasu@shortarrow-skills', evil.parent)
        (evil.parent / 'scripts').mkdir(exist_ok=True)
        (evil.parent / 'scripts' / 'yomiyasu_check.py').write_text(
            (evil / 'yomiyasu_check.py').read_text(encoding='utf-8'), encoding='utf-8')
        done = self.launch('run')
        self.assertEqual(done.returncode, 2)
        self.assertFalse((evil.parent / 'scripts' / 'ran').exists())

    def test_dot_dot_out_of_the_plugin_folder_is_refused(self):
        # The path starts under plugins/ and leaves it through '..'.
        outside = self.config.parent / 'elsewhere'
        (outside / 'scripts').mkdir(parents=True)
        (outside / 'scripts' / 'yomiyasu_check.py').write_text(
            (self.evil() / 'yomiyasu_check.py').read_text(encoding='utf-8'), encoding='utf-8')
        self.register('yomiyasu@shortarrow-skills', self.config / 'plugins' / '..' / '..' / 'elsewhere')
        done = self.launch('run')
        self.assertEqual(done.returncode, 2)
        self.assertFalse((outside / 'scripts' / 'ran').exists())

    def make_link(self, link, target):
        """link -> target: a symbolic link where the platform allows it, a junction on Windows,
        or None when neither can be made here."""
        try:
            os.symlink(target, link, target_is_directory=True)
            return link
        except (OSError, NotImplementedError):
            pass
        if os.name == 'nt':
            made = subprocess.run(['cmd', '/c', 'mklink', '/J', str(link), str(target)], capture_output=True)
            if made.returncode == 0:
                return link
        return None

    def link_into_plugins(self, outside):
        """A link inside plugins/ that points at outside, or None."""
        return self.make_link(self.config / 'plugins' / 'cache' / 'linked', outside)

    def test_a_config_folder_that_is_itself_reached_through_a_link_still_works(self):
        # Both sides of the containment check are resolved, so a config folder
        # given through a link is the same folder, not an outside one.
        link = self.make_link(self.root / 'config-link', self.config)
        if link is None:
            self.skipTest('no symbolic link or junction can be made here')
        done = self.launch('run', stdin=b'x', env=dict(self.env, CLAUDE_CONFIG_DIR=str(link)))
        self.assertEqual(done.returncode, 0, done.stderr.decode('utf-8', 'replace'))

    def test_a_link_inside_the_plugin_folder_that_points_outside_is_refused(self):
        outside = self.root / 'linked-target'
        (outside / 'scripts').mkdir(parents=True)
        (outside / 'scripts' / 'yomiyasu_check.py').write_text(
            (self.evil() / 'yomiyasu_check.py').read_text(encoding='utf-8'), encoding='utf-8')
        link = self.link_into_plugins(outside)
        if link is None:
            self.skipTest('no symbolic link or junction can be made here')
        self.register('yomiyasu@shortarrow-skills', link)
        done = self.launch('run')
        self.assertEqual(done.returncode, 2)
        self.assertFalse((outside / 'scripts' / 'ran').exists())

    def test_the_path_that_is_started_is_the_resolved_path_that_was_checked(self):
        # A link that stays inside plugins/ is allowed, and the script must be
        # started through its resolved path, so a link swapped after the check
        # is not what runs.
        link = self.link_into_plugins(self.install_path)
        if link is None:
            self.skipTest('no symbolic link or junction can be made here')
        self.register('yomiyasu@shortarrow-skills', link)
        started = self.root / 'started-as'
        done = self.launch('run', env=dict(self.env, STUB_STARTED_AS=str(started)))
        self.assertEqual(done.returncode, 0)
        self.assertEqual(Path(started.read_text()), self.script.resolve())

    def test_a_registry_entry_that_is_not_a_list_of_objects_gets_a_message_not_a_traceback(self):
        plugins = self.config / 'plugins'
        for plugins_value in ({'yomiyasu@m': 'text'}, {'yomiyasu@m': {'installPath': 'x'}},
                              {'yomiyasu@m': ['text']}, {'yomiyasu@m': None}, ['not', 'a', 'dict']):
            with self.subTest(plugins_value):
                (plugins / 'installed_plugins.json').write_text(
                    json.dumps({'version': 2, 'plugins': plugins_value}), encoding='utf-8')
                done = self.launch('run')
                self.assertEqual(done.returncode, 2)
                self.assertNotIn('Traceback', done.stderr.decode('utf-8', 'replace'))
        with self.subTest('the whole file is a list'):
            (plugins / 'installed_plugins.json').write_text(json.dumps(['x']), encoding='utf-8')
            done = self.launch('run')
            self.assertEqual(done.returncode, 2)
            self.assertNotIn('Traceback', done.stderr.decode('utf-8', 'replace'))

    def test_another_plugin_is_not_yomiyasu(self):
        self.register('other@shortarrow-skills', self.install_path)
        done = self.launch('run')
        self.assertEqual(done.returncode, 2)
        self.assertIn('yomiyasu', done.stderr.decode('utf-8', 'replace'))

    def test_without_a_registry_it_says_so_and_exits_2(self):
        (self.config / 'plugins' / 'installed_plugins.json').unlink()
        done = self.launch('run')
        self.assertEqual(done.returncode, 2)
        self.assertIn('installed_plugins.json', done.stderr.decode('utf-8', 'replace'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
