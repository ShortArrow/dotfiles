#!/usr/bin/env perl
# The gpg --clearsign check lives in pretooluse.py, which runs it with the other
# command checks in one process; this name stays for its own tests and for
# settings that still list the checks one by one. The file is looked up beside
# the real place of this link (the installed copy is a link into the checkout),
# the old body in legacy-checks/ answers when the entry or python is absent, and
# a check that cannot run at all refuses (exit 2).
use strict;
use warnings;
use Cwd qw(abs_path);
use File::Basename qw(dirname);
use File::Temp qw(tempfile);
my $dir = dirname(abs_path($0) // $0);
my $entry = "$dir/pretooluse.py";
my $old = "$dir/legacy-checks/check-gpg-clearsign.pl";
my $input = do { local $/; <STDIN> } // '';
my ($handle, $saved) = tempfile(UNLINK => 1);
binmode $handle;
print {$handle} $input;
close $handle;
if (-s $entry) {
  # Not exec: a python that starts and fails leaves a non-zero status, and then the old body answers.
  for my $python ('python', 'python3') {
    my $out = `$python "$entry" --only gpg-clearsign < "$saved" 2>/dev/null`;
    if ($? == 0 && $out =~ s/\Apretooluse-ran(?:\n|\z)//) { print $out; exit 0; }
  }
}
if (-f $old) {
  open(STDIN, '<', $saved) or die "cannot reread the input: $!";
  exec($^X, $old);
}
print STDERR "check-gpg-clearsign.pl: neither pretooluse.py (with python) nor legacy-checks/check-gpg-clearsign.pl found beside $dir\n";
exit 2;
