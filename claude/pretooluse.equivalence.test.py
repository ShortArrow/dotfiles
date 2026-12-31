"""Every command an old check refused is still refused, with the same words.

Run: python claude/pretooluse.equivalence.test.py

legacy-checks/ holds the five scripts as they were before pretooluse.py took
their place (check-gh-body.py is the same file in both). Each command of the
corpus goes to the old script and to the new check, and the two must give the
same verdict, kind and reason. The corpus is every `check deny|allow '...'`
line of the old test suites plus the shapes below that those suites lack.

The gpg-cache and decision-model checks need a repository, a key and an
endpoint; their own suites run against the new code through the old names.
Here they only have to stay silent for these commands, as the old ones do in a
folder that is no repository and with no endpoint configured.
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location('pretooluse', HERE / 'pretooluse.py')
pretooluse = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pretooluse)

SHIPPED_BUDGET = pretooluse.BUDGET
LEGACY = HERE / 'legacy-checks'
BASH = pretooluse.shell_path()  # the bash git ships with: plain `bash` on Windows may be WSL's
OLD = {
    'attribution': [BASH, str(LEGACY / 'check-attribution.sh')],
    'machine-guards': [BASH, str(LEGACY / 'check-machine-guards.sh')],
    'gpg-clearsign': [BASH, '-c', 'exec perl "$0"', str(LEGACY / 'check-gpg-clearsign.pl')],
    'gpg-cache': [BASH, str(LEGACY / 'check-gpg-cache.sh')],
    'judge': [BASH, str(LEGACY / 'judge-command.sh')],
}
SUITES = ('check-attribution.test.sh', 'check-machine-guards.test.sh', 'check-gpg-clearsign.test.sh')
CHECK_LINE = re.compile(r"^check\s+(?:deny|allow)\s+'(.*)'\s*$")

EXTRA = [
    # attribution: the gate and the marks, in both shells and as a bare link
    'git commit -m "x\n\nClaude-Session: https://claude.ai/code/session_01ABC"',
    'git commit -m "feat: x" -m "Co-Authored-By: Claude <noreply@anthropic.com>"',
    'gh pr create --body "Generated with Claude Code"',
    'gh pr create --body "see https://claude.ai/code/session_01ABC"',
    'gh issue comment 3 --body "Co-authored-by: dependabot[bot]"',
    'git log --grep="Claude-Session:"',
    'grep -rn "Co-Authored-By: Claude" .',
    'echo "Generated with Claude Code"',
    'git commit -m "co-authored-by: claude"',
    # machine guards: launch verbs, quoting, case, several lines
    'Start-Process "C:\\Program Files\\Bitwarden\\Bitwarden.exe"',
    'START-PROCESS -FilePath zebar',
    '\u017ftart-process zebar',  # long s: GNU grep -i folds it to s in a UTF-8 locale
    'Invo\u212ae-Item glazewm',  # Kelvin sign folds to k
    'start-process code-in\u017fiders',
    'git config --global commit.gpg\u017fign true',
    'git config --global user.\u017figning\u212aey ABC',
    'cd x; start glazewm',
    'echo hi\nstart glazewm',
    'echo "start glazewm"',
    'glazewm command wm-exit',
    'schtasks /run /tn zebar',
    'Start-Process -NoNewWindow code',
    'Start-Process "C:\\Users\\x\\AppData\\Local\\Programs\\Microsoft VS Code\\Code.exe"',
    'start code-insiders',
    'code .',
    'echo decode && start-process notepad',
    'git config --global user.signingkey ABC',
    'git config --global --get user.signingkey',
    'git config --global --list',
    'git config --global gpg.program /x/gpg',
    'git config --global commit.gpgsign true',
    'git config user.signingkey ABC',
    'git config --global core.editor vim',
    'git config\n--global\ngpg.format openpgp',
    'git  config --global GPG.PROGRAM x',
    # gpg --clearsign: segments, wrappers, quotes, other spaces
    'gpg --clearsign',
    'gpg --clear-sign x',
    'GPG --CLEARSIGN x',
    'sudo gpg --clearsign x',
    'command gpg --clearsign x',
    'exec gpg --clearsign x',
    'cmd /c gpg --clearsign x',
    'cmd /k gpg --clearsign x',
    'gpg --clear\u017fign x',  # long s: Perl's /i folds it to s
    'cmd /\u212a gpg --clearsign x',  # Kelvin sign folds to k
    'cmd /c "gpg --clearsign x"',
    'echo "gpg --clearsign"',
    'echo gpg --clearsign',
    'grep -- --clearsign file',
    'git commit -m "mention gpg --clearsign"',
    'x; gpg --clearsign',
    'x && gpg\u00a0--clearsign y',
    'gpg\u3000--clearsign y',
    'gpg --clearsign\u0085',
    '(gpg --clearsign x)',
    '{ gpg --clearsign x; }',
    'a | gpg --clearsign',
    'gpg\n--clearsign',
    "echo 'a;b' ; gpg --clearsign",
    'echo "a;b|c" | gpg --clearsign',
    '"gpg" --clearsign',
    "'gpg.exe' --clearsign",
    '/usr/bin/gpg --clearsign',
    'C:\\Program Files\\GnuPG\\bin\\gpg.exe --clearsign',
    '& gpg --clearsign',
    '. gpg --clearsign',
    '! gpg --clearsign',
    '${gpg} --clearsign',
    '$gpg --clearsign',
    '"$gpg" --clearsign',
    '$(git config gpg.program) --clearsign',
    '"$(git config --get gpg.program)" --clearsign',
    'gpg2 --clearsign',
    'gpg3 --clearsign',
    'mygpg --clearsign',
    'gpg --clearsigned',
    'gpg --clearsign-x',
    'gpg --clearsign\tx',
    'sudo',
    '',
    '   ',
    # signed operations that stop at the first test (no repository here)
    'git commit -m x',
    'git merge main --no-gpg-sign',
    'git -c commit.gpgsign=false commit -m x',
    'echo git commit',
    # gh body: no file, so the same verdict as the module's own main
    'gh pr create --title t --body "ascii only"',
    'gh pr create --title t --body "日本語の本文を直接渡す。これは拒否されるはず。"',
    'gh pr create --body-file -',
    'gh issue create --body-file "no-such-file.md"',
    'echo gh pr create',
    # line ends and quoting that the first corpus lacked
    'Start-Process code\r\nWrite-Host done',
    'start zebar\r\n',
    'git config --global user.signingkey X\r\n',
    'gpg --clearsign\r\n',
    '"gpg\n" --clearsign x',
    '"gpg.exe\n" --clearsign x',
    'sudo "gpg\n" --clearsign x',
    'start-process\u0131 zebar',
    'START-PROCESS zebar',
    'start-process x; start-process zebar',
    'start-process x | zebar',
    'x; start   glazewm',
    'x;start glazewm',
    '  start zebar',
    'echo start zebar',
    'git commit -m "a\x00b"',
    'git commit -m x\x00 -m "Claude-Session: x"',
]


def corpus():
    commands = list(EXTRA)
    for name in SUITES:
        for line in (HERE / name).read_text(encoding='utf-8').splitlines():
            found = CHECK_LINE.match(line)
            if found:
                commands.append(found.group(1).replace("'\\''", "'"))
    return list(dict.fromkeys(commands))


def run_old(name, payload, env):
    done = subprocess.run(OLD[name], input=json.dumps(payload).encode('utf-8'), capture_output=True, env=env)
    text = done.stdout.decode('utf-8').strip()
    return json.loads(text) if text else None


def without_ran(text):
    """The entry's output without its first line, which only says that it ran."""
    if not text:
        return ''  # the entry gave no answer at all: the caller falls back to the old checks
    first, _, rest = text.partition('\n')
    assert first == pretooluse.RAN, text
    return rest


class Equivalence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        for name in [n for n in os.environ if n.startswith('SYSTEMONE_')]:
            del os.environ[name]  # the old scripts and the shell comparisons would inherit them
        cls.scratch = tempfile.mkdtemp()  # a folder that is no repository
        # the user's own git settings (gpg.format, a signing key) must not reach the cases
        empty_config = str(Path(cls.scratch, 'gitconfig'))
        Path(empty_config).write_text('')
        cls.env = dict(os.environ, SYSTEMONE_ENV_FILE=str(Path(cls.scratch, 'absent.env')),
                       GIT_CONFIG_GLOBAL=empty_config, GIT_CONFIG_NOSYSTEM='1')
        for name in ('SYSTEMONE_ENV_FILE', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM'):
            os.environ[name] = cls.env[name]
        cls.commands = corpus()

    def setUp(self):
        # The budget belongs to one hook process; a test method makes many calls, so it gets
        # an unlimited one. The shipped value is checked in test_the_budget_fits_inside_the_hook_limit.
        pretooluse.BUDGET = 10 ** 6
        pretooluse.STARTED = __import__('time').monotonic()

    def tearDown(self):
        pretooluse.BUDGET = SHIPPED_BUDGET

    def payload(self, command):
        return {'tool_name': 'Bash', 'tool_input': {'command': command}, 'cwd': self.scratch}

    def test_corpus_is_not_trivial(self):
        self.assertGreater(len(self.commands), 120)

    def compare(self, name):
        def old(command):
            return run_old(name, self.payload(command), self.env)
        with ThreadPoolExecutor(max_workers=4) as pool:
            olds = list(pool.map(old, self.commands))
        refused = 0
        for command, before in zip(self.commands, olds):
            after = pretooluse.CHECKS[name](self.payload(command))
            with self.subTest(check=name, command=command):
                if '\r' in command and before is None and after is not None and os.name != 'nt':
                    continue  # Git for Windows' grep drops a line's CR and GNU grep keeps it: the new check does the former
                if before is None and after is not None and ('\u017f' in command or '\u212a' in command):
                    continue  # GNU grep folds them in a UTF-8 locale and Git for Windows' grep does not: the new check folds
                self.assertEqual(before, after)
            refused += before is not None
        return refused

    def test_attribution(self):
        self.assertGreater(self.compare('attribution'), 3)

    def test_machine_guards(self):
        self.assertGreater(self.compare('machine-guards'), 8)

    def test_gpg_clearsign(self):
        self.assertGreater(self.compare('gpg-clearsign'), 15)

    def test_gpg_cache_and_judge_stay_silent_here(self):
        for command in self.commands:
            for name in ('gpg-cache', 'judge'):
                with self.subTest(check=name, command=command):
                    self.assertIsNone(run_old(name, self.payload(command), self.env))
                    self.assertIsNone(pretooluse.CHECKS[name](self.payload(command)))

    def raw_run(self, name, raw, new):
        argv = [sys.executable, str(HERE / 'pretooluse.py'), '--only', name] if new else OLD[name]
        done = subprocess.run(argv, input=raw, capture_output=True, env=self.env)
        text = done.stdout.decode('utf-8')
        text = without_ran(text).strip() if new else text.strip()
        return json.loads(text) if text else None

    def test_input_that_jq_reads_and_a_strict_parser_does_not(self):
        command = 'git commit -m "Claude-Session: x"; start zebar; gpg --clearsign'
        body = json.dumps({'tool_input': {'command': command}}).encode()
        other = json.dumps({'tool_input': {'command': 'start zebar'}}).encode()
        shapes = {
            'byte order mark': b'\xef\xbb\xbf' + body,
            'raw invalid byte': body.replace(b'start', b'st\xffart start'),
            'trailing text': body + b'\nnot json',
            'second document': body + b'\n' + other,
            'leading newline': b'\n' + body,
            'array command': json.dumps({'tool_input': {'command': ['start-process', 'zebar']}}).encode(),
            'object command': json.dumps({'tool_input': {'command': {'a': 'start zebar'}}}).encode(),
            'number command': json.dumps({'tool_input': {'command': 5}}).encode(),
            'false command': json.dumps({'tool_input': {'command': False}}).encode(),
            'lone surrogate': b'{"tool_input":{"command":"start zebar \\ud800"}}',
            'tool_input a string': json.dumps({'tool_input': 'start zebar'}).encode(),
            'not json': b'start zebar',
            'empty': b'',
        }
        for name in ('attribution', 'machine-guards', 'gpg-clearsign'):
            for label, raw in shapes.items():
                with self.subTest(check=name, input=label):
                    old = self.raw_run(name, raw, False)
                    if label in ('trailing text', 'second document'):
                        # jq reads on past the first document; the entry gives no answer, so the old body decides.
                        self.assertIsNone(self.raw_run(name, raw, True))
                    elif old is not None:  # whatever an old script refused, the new one refuses in the same words
                        self.assertEqual(old, self.raw_run(name, raw, True))
                    # Where the old script gave up on input it could not parse (the perl one on a byte
                    # order mark, a bad byte or a second document) and so allowed, the new one reads
                    # what jq reads and may refuse: the stricter side, and no refusal is lost.

    def test_a_long_line_does_not_make_the_guards_slow(self):
        import time
        command = 'echo "' + 'start-process x ' * 10000 + '"; gpg --clearsign'
        started = time.monotonic()
        verdict = pretooluse.CHECKS['machine-guards'](self.payload(command))
        pretooluse.CHECKS['gpg-clearsign'](self.payload(command))
        self.assertLess(time.monotonic() - started, 2.0)
        self.assertIsNone(verdict)

    def test_a_launch_past_the_scan_limit_is_still_refused(self):
        command = 'echo ' + 'x' * 25000 + '; start code'
        self.assertIsNotNone(run_old('machine-guards', self.payload(command), self.env))
        self.assertIsNotNone(pretooluse.CHECKS['machine-guards'](self.payload(command)))

    def test_a_hung_git_is_given_up_on_after_one_step_not_the_whole_budget(self):
        import time
        stubs = Path(tempfile.mkdtemp())
        git = stubs / 'git'
        git.write_text('#!/usr/bin/env bash\ncase "$1" in rev-parse) exit 0;; esac\nsleep 60 &\nwait\n')
        git.chmod(0o755)
        saved = os.environ['PATH']
        os.environ['PATH'] = str(stubs) + os.pathsep + saved
        try:
            started = time.monotonic()
            with self.assertRaises(pretooluse.Skipped):
                pretooluse.check_gpg_cache(self.payload('git commit -m x'))
            self.assertLess(time.monotonic() - started, 20)
        finally:
            os.environ['PATH'] = saved

    def test_long_runs_of_spaces_stay_fast(self):
        import time
        for command in ('echo' + ' ' * 160000 + 'x; gpg --clearsign', 'gpg' + ' ' * 160000 + '--clearsign'):
            started = time.monotonic()
            verdict = pretooluse.CHECKS['gpg-clearsign'](self.payload(command))
            self.assertLess(time.monotonic() - started, 3.0)
            self.assertIsNotNone(verdict)

    def test_signing_key_reaches_gpg_as_written(self):
        repo = self.make_signing_repo()
        (repo / 'a@example.com').write_text('')
        stub = repo / 'fakegpg'
        # Knows only the exact key given in KEYFILE: -K succeeds for it, the trial signature fails.
        stub.write_text('#!/usr/bin/env bash\nwant=$(cat "$(dirname "$0")/keyfile")\nall="$*"\n'
                        'while [ $# -gt 0 ]; do case "$1" in -K|--local-user) k=$2; shift;; esac; shift; done\n'
                        '[ "$k" = "$want" ] || exit 2\n'
                        'case "$all" in *--clearsign*) exit 1;; esac\nexit 0\n')
        stub.chmod(0o755)
        self.git('config', 'gpg.program', stub.as_posix())
        for key in ("O'Brien", '*@example.com', 'a@example.com', '[f]oo', '{a,b}', '~', '@keyfile'):
            (repo / 'keyfile').write_text(key)
            self.git('config', 'user.signingkey', key)
            payload = {'tool_input': {'command': 'git commit -m x'}, 'cwd': str(repo)}
            with self.subTest(key=key):
                old = run_old('gpg-cache', payload, self.env)
                self.assertIsNotNone(old)
                self.assertEqual(old, pretooluse.CHECKS['gpg-cache'](payload))

    def test_env_file_reads_as_the_shell_reads_it(self):
        files = ['SYSTEMONE_BASE_URL=http://x:1\nSYSTEMONE_MODEL=m\n',
                 '# comment\nexport SYSTEMONE_MODEL="m n"\nSYSTEMONE_BASE_URL=\'http://x\'\n',
                 'SYSTEMONE_MODE=ask # on\nSYSTEMONE_ASK_AT=0.5\n',
                 'SYSTEMONE_MODE=ask;\nSYSTEMONE_ASK_AT=0.5\n',
                 'M=ask\nSYSTEMONE_MODE=$M\n',
                 'SYSTEMONE_MODE=ask SYSTEMONE_ASK_AT=0.5\n']
        for index, text in enumerate(files):
            path = Path(self.scratch, f'env{index}')
            path.write_bytes(text.encode())
            shell = subprocess.run([BASH, '-c', 'set -a; . "$1" >/dev/null 2>&1; env -0', 'bash',
                                    str(path).replace('\\', '/')], capture_output=True)
            pairs = (i.decode().partition('=') for i in shell.stdout.split(b'\0'))
            want = {k: v for k, _, v in pairs if k.startswith('SYSTEMONE_') and k != 'SYSTEMONE_ENV_FILE'}
            with self.subTest(file=text):
                self.assertEqual(want, {k: v for k, v in pretooluse.read_env_file(path).items() if k != "SYSTEMONE_ENV_FILE"})

    def make_signing_repo(self):
        repo = Path(tempfile.mkdtemp())
        self.git = lambda *a: subprocess.run(['git', *a], cwd=repo, check=True, capture_output=True)
        self.git('init', '-q')
        self.git('config', 'commit.gpgsign', 'true')
        self.git('config', 'user.signingkey', 'KEY')
        return repo

    def test_gpg_program_in_the_forms_the_old_script_ran(self):
        repo = self.make_signing_repo()
        stub = repo / 'fakegpg'
        stub.write_text('#!/usr/bin/env bash\ncase "$*" in *--clearsign*) exit 1;; esac\nexit 0\n')
        stub.chmod(0o755)
        msys = lambda p: '/' + p.as_posix()[0].lower() + p.as_posix()[2:]
        forms = [stub.as_posix(), './fakegpg'] + ([msys(stub)] if os.name == 'nt' else [])
        cwds = [str(repo)] + ([msys(repo)] if os.name == 'nt' else [])
        for program in forms:
            for cwd in cwds:
                self.git('config', 'gpg.program', program)
                payload = {'tool_input': {'command': 'git commit -m x'}, 'cwd': cwd}
                with self.subTest(program=program, cwd=cwd):
                    old = run_old('gpg-cache', payload, self.env)
                    self.assertIsNotNone(old)
                    self.assertEqual(old, pretooluse.CHECKS['gpg-cache'](payload))

    def test_empty_gpg_format_is_not_openpgp(self):
        repo = self.make_signing_repo()
        self.git('config', 'gpg.format', '')
        payload = {'tool_input': {'command': 'git commit -m x'}, 'cwd': str(repo)}
        self.assertIsNone(run_old('gpg-cache', payload, self.env))
        self.assertIsNone(pretooluse.CHECKS['gpg-cache'](payload))

    def test_gh_body_is_the_module_itself(self):
        spec = importlib.util.spec_from_file_location('gh_body', HERE / 'check-gh-body.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for command in self.commands:
            with self.subTest(command=command):
                self.assertEqual(module.verdict(self.payload(command)),
                                 pretooluse.CHECKS['gh-body'](self.payload(command)))

    def entry_output(self, command):
        done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')],
                              input=json.dumps(self.payload(command)).encode('utf-8'),
                              capture_output=True, env=self.env)
        return without_ran(done.stdout.decode('utf-8'))

    def test_a_command_two_checks_refuse_gets_one_line_from_the_first_of_them(self):
        # attribution, then machine guards, then gpg --clearsign: the order the old settings listed them
        cases = (('git commit -m "Claude-Session: x"; start zebar', 'Attribution trailer'),
                 ('start zebar; gpg --clearsign', 'GUI apps'),
                 ('git commit -m "Claude-Session: x"; gpg --clearsign', 'Attribution trailer'),
                 ('git config --global user.signingkey X; gpg --clearsign', 'Global signing config'))
        for command, first in cases:
            with self.subTest(command=command):
                out = self.entry_output(command)
                self.assertEqual(len(out.strip().splitlines()), 1, out)  # it stops at the first refusal
                self.assertIn(first, json.loads(out)['hookSpecificOutput']['permissionDecisionReason'])

    def test_every_signed_operation_is_looked_at_by_the_signing_key_check(self):
        repo = self.make_signing_repo()
        stub = repo / 'fakegpg'
        stub.write_text('#!/usr/bin/env bash\ncase "$*" in *--clearsign*) exit 1;; esac\nexit 0\n')
        stub.chmod(0o755)
        self.git('config', 'gpg.program', stub.as_posix())
        for operation in ('commit', 'merge', 'tag', 'rebase', 'cherry-pick', 'revert', 'am'):
            payload = {'tool_input': {'command': f'git {operation} x'}, 'cwd': str(repo)}
            with self.subTest(operation=operation):
                old = run_old('gpg-cache', payload, self.env)
                self.assertIsNotNone(old)
                self.assertEqual(old, pretooluse.CHECKS['gpg-cache'](payload))
        for command in ('git status', 'git log', 'git push', 'git diff', 'git fetch', 'git pull',
                        'git checkout x', 'git stash', 'git add x', 'git branch x'):
            payload = {'tool_input': {'command': command}, 'cwd': str(repo)}
            with self.subTest(command=command):
                self.assertIsNone(pretooluse.CHECKS['gpg-cache'](payload))

    def test_input_python_cannot_read_gives_no_answer_so_the_old_checks_decide(self):
        for raw in (b'{"n":' + b'1' * 4301 + b',"tool_input":{"command":"x"}}', b'[1]', b'not json', b''):
            done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')], input=raw, capture_output=True, env=self.env)
            with self.subTest(raw=raw[:12]):
                self.assertEqual((done.returncode, done.stdout), (1, b''))
        done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py'), '--only', 'nonsense'], input=b'{}',
                              capture_output=True, env=self.env)
        self.assertEqual((done.returncode, done.stdout), (1, b''))

    def test_the_marker_is_printed_once_the_checks_have_finished(self):
        seen = []

        def watching(payload):
            seen.append(sys.stdout.buffer.getvalue())  # what the entry has printed so far
        self.run_main_with({n: watching for n in pretooluse.CHECKS})
        self.assertEqual(seen, [b''] * 6)
        out = self.run_main_with({n: (lambda payload: None) for n in pretooluse.CHECKS})
        self.assertEqual(out, '')  # run_main_with strips the marker; what is left is the verdict
        done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')],
                              input=b'{"tool_input":{"command":"ls"}}', capture_output=True, env=self.env)
        self.assertEqual(done.stdout.decode().strip(), pretooluse.RAN)

    def test_text_after_the_first_document_is_left_to_the_old_checks(self):
        raw = b'{}\n{"tool_input":{"command":"start zebar"}}'
        done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')], input=raw, capture_output=True, env=self.env)
        self.assertEqual((done.returncode, done.stdout), (1, b''))
        done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')], input=b'{"tool_input":{"command":"ls"}}\n\n ',
                              capture_output=True, env=self.env)
        self.assertEqual(done.returncode, 0)

    def test_a_working_directory_is_read_as_the_old_scripts_read_it(self):
        if os.name != 'nt':
            self.assertEqual(pretooluse.windows_path('/work/x\n'), '/work/x')
            return
        self.assertEqual(pretooluse.windows_path('C:\\work\n'), 'C:\\work')
        self.assertEqual(os.path.normcase(pretooluse.windows_path('/c/work')).replace('\\', '/'), 'c:/work')
        shell = pretooluse.shell_path()
        said = subprocess.run([shell, '-c', 'cd /tmp && pwd -W'], capture_output=True, text=True).stdout.strip()
        # Git for Windows' own /tmp, even when <this drive>:\\tmp also exists
        self.assertTrue(os.path.samefile(pretooluse.windows_path('/tmp'), said))  # one may be spelt with an 8.3 alias

    def test_cygpath_gets_names_with_quotes_braces_and_non_ascii_as_they_are(self):
        if os.name != 'nt':
            self.skipTest('Git for Windows paths only')
        for name in ("it's", 'a{b,c}', 'x[id]', '日本語', 'ideo\u3000'):
            with self.subTest(name=name):
                self.assertEqual(os.path.normcase(pretooluse.windows_path('/c/work/' + name)),
                                 os.path.normcase('C:\\work\\' + name))
        self.assertEqual(os.path.normcase(pretooluse.windows_path('/c/work/x\0')), os.path.normcase('C:\\work\\x'))

    def test_a_cygpath_that_hangs_is_cut_off_at_the_step_limit_not_when_it_ends(self):
        if os.name != 'nt':
            self.skipTest('Git for Windows paths only')
        import time
        real_run = subprocess.run
        def hanging(argv, **kwargs):
            return real_run([argv[0], '-c', 'sleep 8'], **{k: v for k, v in kwargs.items() if k != 'env'}) \
                if 'cygpath' in ' '.join(argv) else real_run(argv, **kwargs)
        pretooluse.STARTED, pretooluse.BUDGET = time.monotonic(), 1
        subprocess.run = hanging
        try:
            started = time.monotonic()
            with self.assertRaises(pretooluse.Skipped):  # no verdict, which a mandatory check turns into a refusal
                pretooluse.windows_path('/tmp/x')
            self.assertLess(time.monotonic() - started, 4)
        finally:
            subprocess.run = real_run
            pretooluse.BUDGET = 10 ** 6

    def test_a_nul_in_a_windows_style_cwd_is_dropped_as_bash_drops_it(self):
        self.assertEqual(pretooluse.windows_path('C:\\work\0\n'), 'C:\\work')

    def run_main_with(self, checks):
        """Runs main() with the given checks in place of the real ones; returns the stdout text."""
        import io
        real_checks, real_stdin, real_stdout = pretooluse.CHECKS, sys.stdin, sys.stdout
        out = io.BytesIO()

        class Out:
            buffer = out
            def write(self, text): pass
            def flush(self): pass
        sys.stdin = type('In', (), {'buffer': io.BytesIO(b'{"tool_input":{"command":"x"}}')})()
        sys.stdout = Out()
        pretooluse.CHECKS = checks
        try:
            pretooluse.main([])
        finally:
            pretooluse.CHECKS, sys.stdin, sys.stdout = real_checks, real_stdin, real_stdout
        return without_ran(out.getvalue().decode('utf-8'))

    def recorder(self, calls, name, result=None):
        def check(payload):
            calls.append(name)
            if isinstance(result, Exception):
                raise result
            return result
        return check

    def test_the_entry_runs_all_six_checks_in_the_entrys_own_order(self):
        names = list(pretooluse.CHECKS)
        self.assertEqual(names, ['attribution', 'machine-guards', 'gpg-clearsign', 'gpg-cache', 'gh-body', 'judge'])
        calls = []
        self.run_main_with({n: self.recorder(calls, n) for n in names})
        self.assertEqual(calls, names)

    def test_a_check_with_no_verdict_does_not_stop_the_ones_after_it(self):
        calls = []
        checks = {n: self.recorder(calls, n, pretooluse.Skipped('slow') if n == 'gh-body' else None)
                  for n in pretooluse.CHECKS}
        self.run_main_with(checks)
        self.assertEqual(calls, list(pretooluse.CHECKS))

    def test_the_first_refusal_stops_the_checks_and_only_the_decision_model_still_runs(self):
        calls = []
        refusal = {'hookSpecificOutput': {'permissionDecision': 'deny'}}
        checks = {n: self.recorder(calls, n, refusal if n == 'gpg-cache' else None) for n in pretooluse.CHECKS}
        out = self.run_main_with(checks)
        self.assertEqual(calls, ['attribution', 'machine-guards', 'gpg-clearsign', 'gpg-cache', 'judge'])  # the judge only logs
        self.assertEqual(len(out.strip().splitlines()), 1)

    def test_the_budget_fits_inside_the_hook_limit(self):
        settings = json.loads((HERE / 'settings.sample.json').read_text(encoding='utf-8'))
        limit = min(h['timeout'] for g in settings['hooks']['PreToolUse'] for h in g['hooks'])
        self.assertLessEqual(SHIPPED_BUDGET, limit - 5)  # room for starting python and printing
        self.assertGreaterEqual(SHIPPED_BUDGET, 10)
        self.assertLessEqual(pretooluse.STEP_LIMIT, 10)
        self.assertGreaterEqual(pretooluse.STEP_LIMIT, 3)

    def test_a_call_gets_what_is_left_of_the_budget_and_no_more_than_one_step(self):
        import time
        pretooluse.BUDGET = SHIPPED_BUDGET
        pretooluse.STARTED = time.monotonic()
        self.assertEqual(pretooluse.time_left(), pretooluse.STEP_LIMIT)
        pretooluse.STARTED = time.monotonic() - (SHIPPED_BUDGET - 3)
        self.assertAlmostEqual(pretooluse.time_left(), 3, delta=0.5)
        pretooluse.STARTED = time.monotonic() - SHIPPED_BUDGET - 100
        self.assertEqual(pretooluse.time_left(), 0.5)

    def test_the_entry_gives_the_first_refusal_in_its_own_order(self):
        order = ('attribution', 'machine-guards', 'gpg-clearsign')
        for command in self.commands:
            expected = next((out for out in (pretooluse.CHECKS[n](self.payload(command)) for n in order) if out), None)
            if expected is None:
                continue
            done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')],
                                  input=json.dumps(self.payload(command)).encode('utf-8'),
                                  capture_output=True, env=self.env)
            with self.subTest(command=command):
                self.assertEqual(json.loads(without_ran(done.stdout.decode('utf-8'))), expected)


if __name__ == '__main__':
    unittest.main()
