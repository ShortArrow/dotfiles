#!/usr/bin/env perl
# The gpg --clearsign check now lives in pretooluse.py, which runs it with the
# other command checks in one process. This keeps the old name for its tests.
use strict;
use warnings;
use File::Basename qw(dirname);
my $entry = dirname(__FILE__) . '/pretooluse.py';
exec('python', $entry, '--only', 'gpg-clearsign') or exec('python3', $entry, '--only', 'gpg-clearsign');
