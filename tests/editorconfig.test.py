"""Check .editorconfig against the tracked files and .gitattributes.

.editorconfig describes the format the files already follow; it was written
from them, not the other way round. This test reads every tracked text file as
committed and checks each property .editorconfig gives it: charset,
end_of_line (against .gitattributes too, so the two never disagree),
insert_final_newline, trim_trailing_whitespace, indent_style and indent_size.

A file that already broke a property when .editorconfig was added is listed in
SPLIT with that property, and is not reformatted. An entry that no longer
breaks its property fails the test, so the list shrinks as files are fixed.

Run: python tests/editorconfig.test.py
"""
import collections
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Files that broke a property before .editorconfig existed. Not reformatted.
SPLIT = {
    'bash/src/bash_checkers.sh': {'indent_style'},
    'bash/src/bash_mycolor.sh': {'indent_style'},
    'bash/src/setupapps.sh': {'indent_style'},
    'unixporn/provision.sh': {'indent_style'},
    'pwsh/src/pwsh_myplug.ps1': {'indent_size', 'trim_trailing_whitespace'},
    'pwsh/src/netdrive.ps1': {'indent_size'},
    'claude/notify.ps1': {'indent_size'},
    'claude/migrate-project.ps1': {'indent_size'},
    'glazewm/schedule.ps1': {'indent_size'},
    'windows/MiseBinFarm.ps1': {'indent_size'},
    'windows/ApplyPath.ps1': {'trim_trailing_whitespace'},
    'nvim/src/lua/luadebug.lua': {'indent_size', 'insert_final_newline'},
    'nvim/src/lua/config/_heirline.lua': {'trim_trailing_whitespace'},
    'nvim/src/lua/config/_rust.lua': {'indent_size'},
    'codeinsiders/settings.sample.json': {'indent_size'},
    'winterm/action.json': {'indent_size', 'trim_trailing_whitespace'},
    'waybar/src/config.jsonc': {'indent_size'},
    'zed/src/keymap.json': {'end_of_line'},
    '.vscode/launch.json': {'insert_final_newline'},
    'claude/howtosudo.md': {'insert_final_newline'},
    'zellij/readme.md': {'insert_final_newline'},
    'bash/readme.md': {'trim_trailing_whitespace'},
    'nvim/readme.md': {'indent_size'},
    'lazygit/.gitignore': {'insert_final_newline'},
    'hyprland/hypr/hyprland.conf': {'trim_trailing_whitespace'},
    'unixporn/hyprland.conf': {'trim_trailing_whitespace'},
    'vim/.gvimrc': {'indent_size'},
    'vim/.vimrc': {'indent_style'},
    'waybar/src/style.css': {'indent_size'},
    'bash/src/sudo_lecture.txt': {'indent_size'},
}


def glob_regex(pattern):
    """The regular expression for an EditorConfig glob, matched against a path relative to the root."""
    anchored = '/' in pattern.replace('[/]', '')
    out, i = [], 0
    while i < len(pattern):
        c = pattern[i]
        if pattern.startswith('**', i):
            out.append('.*'); i += 2; continue
        if c == '*':
            out.append('[^/]*')
        elif c == '?':
            out.append('[^/]')
        elif c == '[':
            end = pattern.index(']', i)
            out.append(pattern[i:end + 1]); i = end + 1; continue
        elif c == '{':
            end = pattern.index('}', i)
            out.append('(?:' + '|'.join(glob_regex(p)[1:-1].removeprefix('(?:.*/)?') for p in pattern[i + 1:end].split(',')) + ')')
            i = end + 1; continue
        else:
            out.append(re.escape(c))
        i += 1
    body = ''.join(out).lstrip('/') if anchored else '(?:.*/)?' + ''.join(out)
    return '^' + body + '$'


def read_editorconfig(path):
    """[(regex, {property: value})] in file order."""
    sections, current = [], None
    for raw in path.read_text(encoding='utf-8').splitlines():
        line = raw.strip()
        if not line or line[0] in '#;':
            continue
        if line.startswith('['):
            current = {}
            sections.append((re.compile(glob_regex(line[1:-1])), current))
        elif current is not None:
            key, value = (s.strip().lower() for s in line.split('=', 1))
            current[key] = value
    return sections


def properties(sections, path):
    """The properties .editorconfig gives path, later sections overriding earlier ones."""
    props = {}
    for regex, section in sections:
        if regex.match(path):
            props.update(section)
    return {k: v for k, v in props.items() if v != 'unset'}


def tracked_text_files():
    """{path: committed bytes} for every tracked regular file that is not binary."""
    listing = subprocess.run(['git', 'ls-files', '-s', '-z'], cwd=ROOT, capture_output=True, check=True).stdout
    entries = [e.split('\t', 1) for e in listing.decode().split('\0') if e]
    blobs = {path: meta.split()[1] for meta, path in entries if meta.startswith('100')}
    out = subprocess.run(['git', 'cat-file', '--batch'], cwd=ROOT, capture_output=True, check=True,
                         input=''.join(f'{sha}\n' for sha in blobs.values()).encode()).stdout
    files, pos = {}, 0
    for path in blobs:
        header_end = out.index(b'\n', pos)
        size = int(out[pos:header_end].split()[2])
        data = out[header_end + 1:header_end + 1 + size]
        pos = header_end + 1 + size + 1
        if b'\0' not in data[:8000]:
            files[path] = data
    return files


def gitattributes_eol(paths):
    """{path: 'lf' | 'crlf' | None} as .gitattributes sets it for the checkout."""
    out = subprocess.run(['git', 'check-attr', '-z', '--stdin', 'eol'], cwd=ROOT, capture_output=True, check=True,
                         input='\0'.join(paths).encode()).stdout.decode().split('\0')
    return {out[i]: (out[i + 2] if out[i + 2] in ('lf', 'crlf') else None) for i in range(0, len(out) - 2, 3)}


BLOCK_COMMENTS = (('<#', '#>'), ('/*', '*/'), ('"""', '"""'), ('--[[', ']]'))


def indent_unit(lines):
    """The most common step by which a space-indented line is deeper than the line before it.

    Lines inside a block comment or docstring are skipped: help text is
    indented as prose, not as code.
    """
    steps, previous, closing = collections.Counter(), 0, None
    for line in lines:
        stripped = line.strip()
        if closing:
            if closing in stripped:
                closing = None
            continue
        opener = next(((o, c) for o, c in BLOCK_COMMENTS if o in stripped), None)
        if opener and opener[1] not in stripped.split(opener[0], 1)[1]:
            closing = opener[1]
        if not stripped:
            continue
        width = len(line) - len(line.lstrip(' '))
        if line[width:width + 1] == '\t':
            continue
        if width > previous:
            steps[width - previous] += 1
        previous = width
    return steps.most_common(1)[0][0] if steps else None


def broken(props, data):
    """The properties in props that the committed data does not follow."""
    bad = set()
    text = data.decode('utf-8', errors='replace')
    if props.get('charset') == 'utf-8':
        try:
            data.decode('utf-8')
        except UnicodeDecodeError:
            bad.add('charset')
        if data.startswith(b'\xef\xbb\xbf'):
            bad.add('charset')
    if props.get('end_of_line') == 'lf' and b'\r\n' in data:
        bad.add('end_of_line')
    lines = text.replace('\r\n', '\n').split('\n')
    if props.get('insert_final_newline') == 'true' and data and not data.endswith(b'\n'):
        bad.add('insert_final_newline')
    if props.get('trim_trailing_whitespace') == 'true' and any(re.search(r'[ \t]$', l) for l in lines):
        bad.add('trim_trailing_whitespace')
    tab_lines = sum(1 for l in lines if l.startswith('\t'))
    space_lines = sum(1 for l in lines if re.match(r' +\S', l))
    if props.get('indent_style') == 'space' and tab_lines:
        bad.add('indent_style')
    if props.get('indent_style') == 'tab' and space_lines:
        bad.add('indent_style')
    if props.get('indent_style') == 'space' and 'indent_size' in props:
        unit = indent_unit(lines)
        if unit is not None and unit != int(props['indent_size']):
            bad.add('indent_size')
    return bad


class EditorConfig(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.config = ROOT / '.editorconfig'
        cls.files = tracked_text_files()

    def sections(self):
        self.assertTrue(self.config.exists(), '.editorconfig is missing')
        text = self.config.read_text(encoding='utf-8')
        self.assertRegex(text, r'(?m)^root\s*=\s*true$')
        return read_editorconfig(self.config)

    def test_every_file_follows_its_properties(self):
        sections = self.sections()
        wrong = {}
        for path, data in self.files.items():
            bad = broken(properties(sections, path), data) - SPLIT.get(path, set())
            if bad:
                wrong[path] = sorted(bad)
        self.assertEqual(wrong, {})

    def test_split_entries_still_break_their_property(self):
        sections = self.sections()
        fixed = {path: sorted(props - broken(properties(sections, path), self.files.get(path, b'')))
                 for path, props in SPLIT.items()}
        self.assertEqual({p: f for p, f in fixed.items() if f}, {})

    def test_end_of_line_agrees_with_gitattributes(self):
        sections = self.sections()
        eols = gitattributes_eol(list(self.files))
        disagree = {path: (properties(sections, path).get('end_of_line'), eol)
                    for path, eol in eols.items()
                    if properties(sections, path).get('end_of_line') not in (None, eol)}
        self.assertEqual(disagree, {})

    def test_globs(self):
        cases = [('*', 'a/b.lua', True), ('*.ps1', 'pwsh/x.ps1', True), ('pwsh/src/*.ps1', 'pwsh/src/x.ps1', True),
                 ('pwsh/src/*.ps1', 'a/pwsh/src/x.ps1', False), ('static/**', 'static/a/b.png', True),
                 ('{go.mod,go.sum}', 'go.sum', True), ('{go.mod,go.sum}', 'x/go.sum', True),
                 ('{pwsh/src,herdr}/*.ps1', 'herdr/a.ps1', True), ('{pwsh/src,herdr}/*.ps1', 'x/herdr/a.ps1', False),
                 ('*.{[cC][mM][dD],[bB][aA][tT]}', 'zebar/start.BAT', True), ('*.Tests.ps1', 'lib/a.Tests.ps1', True)]
        for pattern, path, expected in cases:
            with self.subTest(pattern=pattern, path=path):
                self.assertEqual(bool(re.match(glob_regex(pattern), path)), expected)


if __name__ == '__main__':
    unittest.main(verbosity=1)
