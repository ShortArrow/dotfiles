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


class Equivalence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.scratch = tempfile.mkdtemp()  # a folder that is no repository
        cls.env = dict(os.environ, SYSTEMONE_ENV_FILE=str(Path(cls.scratch, 'absent.env')))
        os.environ['SYSTEMONE_ENV_FILE'] = cls.env['SYSTEMONE_ENV_FILE']
        cls.commands = corpus()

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

    def test_gh_body_is_the_module_itself(self):
        spec = importlib.util.spec_from_file_location('gh_body', HERE / 'check-gh-body.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        for command in self.commands:
            with self.subTest(command=command):
                self.assertEqual(module.verdict(self.payload(command)),
                                 pretooluse.CHECKS['gh-body'](self.payload(command)))

    def test_the_entry_gives_the_first_refusal_in_the_old_order(self):
        order = ('attribution', 'machine-guards', 'gpg-clearsign')
        for command in self.commands:
            expected = next((out for out in (pretooluse.CHECKS[n](self.payload(command)) for n in order) if out), None)
            if expected is None:
                continue
            done = subprocess.run([sys.executable, str(HERE / 'pretooluse.py')],
                                  input=json.dumps(self.payload(command)).encode('utf-8'),
                                  capture_output=True, env=self.env)
            with self.subTest(command=command):
                self.assertEqual(json.loads(done.stdout.decode('utf-8')), expected)


if __name__ == '__main__':
    unittest.main()
