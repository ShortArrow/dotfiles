"""The time the entry may take is bounded per check, a mandatory check that cannot finish refuses,
a failing entry is noticed, and the lookups of git, gpg, curl and bash stay in absolute PATH folders.

Run: python claude/pretooluse.deadlines.test.py
"""
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('pretooluse', HERE / 'pretooluse.py')
pretooluse = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pretooluse)

SHIPPED = {name: getattr(pretooluse, name) for name in ('BUDGET', 'STARTED', 'CHECK_SHARE', 'DEADLINE', 'LOG_ONLY_SECONDS')}


class Deadlines(unittest.TestCase):
    def tearDown(self):
        for name, value in SHIPPED.items():
            setattr(pretooluse, name, value)

    def run_main(self, checks, text=b'{"tool_input":{"command":"x"}}'):
        real = pretooluse.CHECKS, sys.stdin, sys.stdout
        out = io.BytesIO()

        class Out:
            buffer = out

            def write(self, text):
                pass

            def flush(self):
                pass
        sys.stdin = type('In', (), {'buffer': io.BytesIO(text)})()
        sys.stdout = Out()
        pretooluse.CHECKS = checks
        try:
            pretooluse.main([])
        finally:
            pretooluse.CHECKS, sys.stdin, sys.stdout = real
        return out.getvalue().decode('utf-8')

    def quiet(self, name):
        return lambda payload: None

    def test_the_shares_leave_the_last_check_some_of_the_budget(self):
        shares = pretooluse.CHECK_SHARE
        self.assertTrue(set(shares) <= set(pretooluse.CHECKS))
        self.assertLessEqual(sum(shares.values()), pretooluse.BUDGET - 3)

    def test_a_check_gets_its_share_and_not_the_whole_budget(self):
        seen = {}

        def watching(name):
            def check(payload):
                seen[name] = pretooluse.time_left()
            return check
        pretooluse.CHECK_SHARE = {'gpg-cache': 3, 'gh-body': 2}
        pretooluse.STEP_LIMIT, saved = 100, pretooluse.STEP_LIMIT
        try:
            pretooluse.STARTED = time.monotonic()
            self.run_main({name: watching(name) for name in pretooluse.CHECKS})
        finally:
            pretooluse.STEP_LIMIT = saved
        self.assertLessEqual(seen['gpg-cache'], 3)
        self.assertLessEqual(seen['gh-body'], 2)
        self.assertGreater(seen['judge'], 10)  # a check with no share may use what is left

    def test_the_body_check_is_given_what_is_left_not_its_own_eight_seconds(self):
        folder = Path(tempfile.mkdtemp())
        stub = folder / 'check-gh-body.py'
        stub.write_text('VERIFY_TIMEOUT = 8\ndef verdict(payload):\n    return {"seen": VERIFY_TIMEOUT}\n', encoding='utf-8')
        real_here, real_time_left = pretooluse.HERE, pretooluse.time_left
        pretooluse.HERE = folder
        pretooluse.time_left = lambda: 1.5
        try:
            self.assertEqual(pretooluse.check_gh_body({'tool_input': {'command': 'gh pr create'}}), {'seen': 1.5})
        finally:
            pretooluse.HERE, pretooluse.time_left = real_here, real_time_left

    def test_a_mandatory_check_that_cannot_finish_refuses(self):
        def hung(payload):
            raise pretooluse.Skipped('git did not answer in time')
        for name in pretooluse.MANDATORY:
            with self.subTest(check=name):
                checks = {n: (hung if n == name else self.quiet(n)) for n in pretooluse.CHECKS}
                out = self.run_main(checks)
                self.assertTrue(out.startswith('pretooluse-ran\n'))
                self.assertIn('"permissionDecision":"deny"', out)
                self.assertIn(name, out)

    def test_a_signed_commit_from_a_folder_whose_conversion_hangs_is_refused_not_passed(self):
        real_cygpath, real_os_name = pretooluse.cygpath, pretooluse.os.name
        def hung(path):
            raise pretooluse.Skipped('cygpath did not answer in time')
        pretooluse.cygpath, pretooluse.os.name = hung, 'nt'
        try:
            text = json.dumps({'tool_input': {'command': 'git commit -m x'}, 'cwd': '/tmp/x'}).encode()
            out = self.run_main({n: (pretooluse.check_gpg_cache if n == 'gpg-cache' else self.quiet(n)) for n in pretooluse.CHECKS}, text)
        finally:
            pretooluse.cygpath, pretooluse.os.name = real_cygpath, real_os_name
        self.assertIn('"permissionDecision":"deny"', out)
        self.assertIn('gpg-cache', out)

    def test_the_machine_guards_fold_the_long_s_and_the_kelvin_sign_as_gnu_grep_does(self):
        for command in ('\u017ftart-process zebar', 'Invo\u212ae-Item glazewm', 'start-process code-in\u017fiders',
                        'git config --global commit.gpg\u017fign true', 'git config --global user.\u017figning\u212aey ABC'):
            with self.subTest(command=command):
                self.assertIsNotNone(pretooluse.check_machine_guards({'tool_input': {'command': command}}))

    def test_the_folding_does_not_reach_the_patterns_the_old_script_matched_case_sensitively(self):
        command = 'git config --global commit.gpgsign true #--li\u017ft'  # a long s inside a comment is not --list
        self.assertIsNotNone(pretooluse.check_machine_guards({'tool_input': {'command': command}}))

    def test_the_decision_model_still_sees_a_command_another_check_refused(self):
        seen = []
        refuse = lambda payload: pretooluse.deny('refused')
        judge = lambda payload: seen.append(payload) or pretooluse.decision('ask', 'judge')
        out = self.run_main({'attribution': refuse, 'judge': judge})
        self.assertEqual(len(seen), 1)  # it logs the command, as when the six hooks ran side by side
        self.assertIn('refused', out)
        self.assertNotIn('judge', out)  # the refusal stays the answer

    def test_the_refusal_is_written_before_the_decision_model_logs_and_the_log_call_is_short(self):
        seen = {}

        def judge(payload):
            seen['written'] = sys.stdout.buffer.getvalue().decode('utf-8')
            seen['time_left'] = pretooluse.time_left()
        self.run_main({'attribution': lambda payload: pretooluse.deny('refused'), 'judge': judge})
        self.assertIn('refused', seen['written'])
        self.assertLessEqual(seen['time_left'], pretooluse.LOG_ONLY_SECONDS + 0.1)

    def test_the_decision_model_is_not_run_for_a_refusal_when_the_budget_is_nearly_spent(self):
        seen = []
        pretooluse.STARTED = time.monotonic() - (pretooluse.BUDGET - pretooluse.LOG_ONLY_SECONDS + 1)
        out = self.run_main({'attribution': lambda payload: pretooluse.deny('refused'), 'judge': lambda payload: seen.append(1)})
        self.assertEqual(seen, [])
        self.assertIn('refused', out)

    def test_a_broken_decision_model_does_not_change_a_refusal(self):
        def broken(payload):
            raise RuntimeError('x')
        out = self.run_main({'attribution': lambda payload: pretooluse.deny('refused'), 'judge': broken})
        self.assertIn('refused', out)

    def test_an_optional_check_that_cannot_finish_gives_no_verdict(self):
        def hung(payload):
            raise pretooluse.Skipped('slow')
        for name in ('gh-body', 'judge'):
            with self.subTest(check=name):
                checks = {n: (hung if n == name else self.quiet(n)) for n in pretooluse.CHECKS}
                self.assertEqual(self.run_main(checks), 'pretooluse-ran\n')

    def test_when_the_budget_is_spent_before_a_mandatory_check_it_refuses_without_running_it(self):
        ran = []

        def recorder(name):
            def check(payload):
                ran.append(name)
            return check
        pretooluse.BUDGET = 0
        out = self.run_main({n: recorder(n) for n in pretooluse.CHECKS})
        self.assertEqual(ran, [])
        self.assertIn('"permissionDecision":"deny"', out)
        self.assertIn('attribution', out)

    def test_a_hook_that_fails_or_times_out_blocks_the_command(self):
        # Claude Code lets the action go ahead when a PreToolUse command hook times out or fails
        # unless the hook says onFailure "block" (public hooks page, command hook fields).
        settings = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))
        for group in settings['hooks']['PreToolUse']:
            for hook in group['hooks']:
                with self.subTest(matcher=group['matcher']):
                    self.assertEqual(hook.get('onFailure'), 'block')

    def test_the_wrappers_own_limit_leaves_the_harness_limit_far_off(self):
        import re
        settings = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))
        for group in settings['hooks']['PreToolUse']:
            for hook in group['hooks']:
                inner = [int(n) for n in re.findall(r'PT_(?:ENTRY|FALLBACK)_LIMIT:-(\d+)', hook['command'])]
                # a live run lost the wrapper's retry message with 3 s between its 27 s and the harness's 30 s
                self.assertGreaterEqual(hook['timeout'] - max(inner), 30)

    def test_the_slowest_possible_run_stays_inside_the_hook_limit(self):
        limit = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))['hooks']['PreToolUse'][0]['hooks'][0]['timeout']
        slowest = pretooluse.BUDGET + len(pretooluse.CHECKS) * 0.5  # each call keeps half a second at least
        self.assertLess(slowest, limit)


class Lookups(unittest.TestCase):
    def setUp(self):
        self.base = Path(tempfile.mkdtemp())
        self.saved = os.environ['PATH']
        self.saved_cwd = os.getcwd()

    def tearDown(self):
        os.environ['PATH'] = self.saved
        os.chdir(self.saved_cwd)

    def put(self, folder, name, text='#!/bin/sh\nexit 3\n'):
        folder.mkdir(parents=True, exist_ok=True)
        path = folder / name
        path.write_text(text, encoding='utf-8')
        path.chmod(0o755)
        return path

    def test_a_program_is_looked_up_in_absolute_path_folders_in_path_order(self):
        first, second = self.base / 'first', self.base / 'second'
        wanted = self.put(first, 'tool')
        self.put(second, 'tool')
        os.environ['PATH'] = os.pathsep.join([str(first), str(second)])
        self.assertEqual(Path(pretooluse.find_command('tool')), wanted)

    def test_the_working_folder_and_a_relative_path_folder_are_never_searched(self):
        self.put(self.base / 'bin', 'tool')
        os.chdir(self.base)
        for relative in ('bin', '.', ''):
            with self.subTest(path=relative):
                os.environ['PATH'] = relative
                self.assertIsNone(pretooluse.find_command('tool'))

    def test_a_repository_cannot_supply_git_gpg_or_curl(self):
        os.chdir(self.base)
        os.environ['PATH'] = '.' + os.pathsep + str(self.base / 'missing')
        for name in ('git', 'gpg', 'curl'):
            self.put(self.base, name)
            with self.subTest(program=name):
                with self.assertRaises(FileNotFoundError):
                    pretooluse.launch([name, '--version'])

    def test_bash_is_found_in_an_absolute_path_folder_when_git_ships_none(self):
        folder = self.base / 'tools'
        bash = self.put(folder, 'bash')
        os.environ['PATH'] = str(folder)  # no git here, so no bash of git's
        self.assertEqual(Path(pretooluse.shell_path()), bash)

    def test_no_bash_on_path_is_an_error_the_callers_turn_into_no_answer(self):
        os.environ['PATH'] = str(self.base / 'nothing-here')
        with self.assertRaises(FileNotFoundError):
            pretooluse.shell_path()

    def test_a_bare_gpg_program_name_is_looked_up_on_path_as_the_old_script_did(self):
        folder = self.base / 'gpgs'
        self.put(folder, 'my-gpg')
        os.environ['PATH'] = os.pathsep.join([str(folder), self.saved])
        self.assertEqual(pretooluse.run_quiet(['my-gpg', '--batch'], through_bash=True), 3)  # the stub's own exit status

    def test_a_signed_commit_is_refused_when_git_is_found_only_through_a_relative_path_entry(self):
        self.put(self.base, 'git')
        os.chdir(self.base)
        os.environ['PATH'] = '.' + os.pathsep + str(self.base / 'missing')
        verdict = pretooluse.check_gpg_cache({'tool_input': {'command': 'git commit -m x'}, 'cwd': str(self.base)})
        self.assertIn('"permissionDecision":"deny"', json.dumps(verdict, separators=(',', ':')))
        self.assertIn('absolute PATH folder', json.dumps(verdict))

    def test_a_gpg_program_that_does_not_exist_is_refused_and_the_message_names_the_configured_path(self):
        real_git_config, real_run_quiet = pretooluse.git_config, pretooluse.run_quiet
        answers = {'commit.gpgsign': 'true', 'gpg.format': 'openpgp', 'user.signingkey': 'KEY', 'gpg.program': '/gone/bin/gpg'}
        pretooluse.git_config = lambda name, cwd: answers.get(name)
        pretooluse.run_quiet = lambda argv, cwd=None, stdin=None, through_bash=False: 127 if argv[0] == '/gone/bin/gpg' else 0
        try:
            verdict = pretooluse.check_gpg_cache({'tool_input': {'command': 'git commit -m x'}, 'cwd': str(self.base)})
        finally:
            pretooluse.git_config, pretooluse.run_quiet = real_git_config, real_run_quiet
        text = json.dumps(verdict)
        self.assertIn('"permissionDecision": "deny"', text)
        self.assertIn('/gone/bin/gpg', text)
        self.assertIn('gpg.program', text)
        self.assertNotIn('is not in any absolute PATH folder', text)

    def test_a_bare_gpg_program_name_found_only_in_the_working_folder_is_not_run(self):
        self.put(self.base, 'my-gpg')
        os.chdir(self.base)
        os.environ['PATH'] = os.pathsep.join(['.', self.saved])  # bash alone would find ./my-gpg here
        self.assertEqual(pretooluse.run_quiet(['my-gpg', '--batch'], through_bash=True), 127)

    def test_a_program_that_fails_to_start_is_not_reported_as_missing(self):
        real = pretooluse.launch

        def refuse(argv, **kwargs):
            raise PermissionError('denied for a moment')

        pretooluse.launch = refuse
        try:
            with self.assertRaises(pretooluse.Skipped):
                pretooluse.run_quiet(['git', 'rev-parse'])
            with self.assertRaises(pretooluse.Skipped):
                pretooluse.git_config('commit.gpgsign', None)
        finally:
            pretooluse.launch = real


class Notice(unittest.TestCase):
    """A failing entry is written to a log and told once per session."""

    def setUp(self):
        self.home = Path(tempfile.mkdtemp())
        folder = self.home / '.claude'
        folder.mkdir()
        (folder / 'pretooluse.py').write_text('raise SystemExit(1)\n', encoding='utf-8')
        legacy = HERE / 'legacy-checks'
        for name in ('check-attribution.sh', 'check-machine-guards.sh', 'check-gpg-cache.sh', 'judge-command.sh'):
            (folder / name).write_text((legacy / name).read_text(encoding='utf-8'), encoding='utf-8', newline='\n')
        (folder / 'check-gpg-clearsign.pl').write_text((legacy / 'check-gpg-clearsign.pl').read_text(encoding='utf-8'),
                                                       encoding='utf-8', newline='\n')
        (folder / 'check-gh-body.py').write_text((HERE / 'check-gh-body.py').read_text(encoding='utf-8'), encoding='utf-8', newline='\n')
        settings = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))
        self.command = settings['hooks']['PreToolUse'][0]['hooks'][0]['command']
        self.bash = pretooluse.shell_path()

    def call(self, session):
        text = json.dumps({'session_id': session, 'tool_name': 'Bash', 'tool_input': {'command': 'ls'}, 'cwd': str(self.home)})
        env = dict(os.environ, HOME=str(self.home), SYSTEMONE_ENDPOINT='')
        return subprocess.run([self.bash, '-c', self.command], input=text.encode('utf-8'), env=env,
                              capture_output=True, timeout=120)

    def test_the_fallback_writes_a_line_to_the_log(self):
        done = self.call('s1')
        self.assertEqual(done.returncode, 0, done.stderr)
        log = (self.home / '.claude' / 'pretooluse-fallback.log').read_text(encoding='utf-8')
        self.assertIn('the entry did not answer', log)

    def test_the_session_is_told_once_and_only_once(self):
        first, second = self.call('s1'), self.call('s1')
        self.assertIn(b'systemMessage', first.stdout)
        self.assertIn(b'pretooluse-fallback.log', first.stdout)
        self.assertNotIn(b'systemMessage', second.stdout)
        self.assertIn(b'systemMessage', self.call('s2').stdout)  # another session is told again

    def run_with(self, session, **extra_env):
        text = json.dumps({'session_id': session, 'tool_name': 'Bash', 'tool_input': {'command': 'ls'}, 'cwd': str(self.home)})
        env = dict(os.environ, HOME=str(self.home), SYSTEMONE_ENDPOINT='', **extra_env)
        started = time.monotonic()
        done = subprocess.run([self.bash, '-c', self.command], input=text.encode('utf-8'), env=env, capture_output=True, timeout=120)
        return done, time.monotonic() - started

    def have_timeout(self):
        return subprocess.run([self.bash, '-c', 'timeout -k 1 5 true'], capture_output=True).returncode == 0

    def test_an_entry_that_does_not_finish_in_time_refuses(self):
        if not self.have_timeout():
            self.skipTest('no GNU timeout here')
        (self.home / '.claude' / 'pretooluse.py').write_text('import time\ntime.sleep(60)\n', encoding='utf-8')
        done, took = self.run_with('s1', PT_ENTRY_LIMIT='2')
        self.assertEqual(done.returncode, 2, done.stderr)
        self.assertIn(b'did not finish in 2 s', done.stderr)
        self.assertLess(took, 20)

    def test_the_old_checks_together_cannot_pass_their_limit(self):
        if not self.have_timeout():
            self.skipTest('no GNU timeout here')
        for name in ('check-attribution.sh', 'check-machine-guards.sh', 'check-gpg-cache.sh', 'judge-command.sh'):
            (self.home / '.claude' / name).write_text('#!/usr/bin/env bash\ncat >/dev/null\nsleep 1\n', encoding='utf-8', newline='\n')
        done, took = self.run_with('s1', PT_FALLBACK_LIMIT='2')
        self.assertEqual(done.returncode, 2, done.stderr)  # a mandatory check was cut off or never started
        self.assertTrue(b'ran out' in done.stderr or b'could not run' in done.stderr, done.stderr)
        self.assertLess(took, 30)

    def test_a_working_entry_leaves_no_log_and_no_message(self):
        (self.home / '.claude' / 'pretooluse.py').write_text((HERE / 'pretooluse.py').read_text(encoding='utf-8'), encoding='utf-8')
        done = self.call('s9')
        self.assertEqual((done.returncode, done.stdout), (0, b''), done.stderr)
        self.assertFalse((self.home / '.claude' / 'pretooluse-fallback.log').exists())


if __name__ == '__main__':
    unittest.main()
