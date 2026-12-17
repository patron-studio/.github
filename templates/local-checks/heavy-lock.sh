#!/usr/bin/env bash
# heavy-lock.sh v1 — from patron-studio/.github templates/local-checks/.
# Keep every repo's copy identical; change it there first.
#
# Runs a command while holding one machine-wide lock for heavy checks
# (typecheck, full test suites, ci:local), shared by every repo and every
# session on this machine. Sessions take turns instead of all running at once
# and pushing a 16 GB laptop into swap, where every run slows right down.
#
#   scripts/heavy-lock.sh <command> [args...]
#
# Nothing is skipped: a session that finds the lock taken waits, says who
# holds it, then runs its checks in full. The lock is a kernel file lock
# (flock via perl), so a crashed or killed run frees it at once; there is no
# stale lock to clean up.
#
#   HEAVY_LOCK=0                skip the queue for this run
#   HEAVY_LOCK_TIMEOUT=<min>    stop waiting after this many minutes and run
#                               anyway (default 45)
#   CI=true                     no lock (a CI runner is a machine of its own)
#
# A command run through this script sees HEAVY_LOCK_HELD=1, so a nested call
# (a hook inside ci:local, say) runs straight through instead of waiting on
# itself. A hook wraps itself with:
#
#   if [ -z "${HEAVY_LOCK_HELD:-}" ]; then
#     exec bash scripts/heavy-lock.sh sh -e "$0" "$@"
#   fi
set -u

if [ "$#" -eq 0 ]; then
  echo 'Usage: heavy-lock.sh <command> [args...]' >&2
  exit 2
fi

if [ "${CI:-}" = true ] || [ "${HEAVY_LOCK:-1}" = 0 ] || [ -n "${HEAVY_LOCK_HELD:-}" ]; then
  export HEAVY_LOCK_HELD=1
  exec "$@"
fi
# Set before every exec below too, so a hook that re-runs itself under the
# lock (`exec heavy-lock.sh sh -e "$0"`) never loops when the lock is skipped.
export HEAVY_LOCK_HELD=1

if ! command -v perl >/dev/null 2>&1; then
  echo 'heavy-lock: perl not found; running without the queue.' >&2
  exec "$@"
fi

dir="${XDG_CACHE_HOME:-$HOME/.cache}/patron-checks"
if ! mkdir -p "$dir" 2>/dev/null || [ ! -w "$dir" ]; then
  echo "heavy-lock: cannot write $dir; running without the queue." >&2
  exec "$@"
fi

repo=$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")
export HEAVY_LOCK_LABEL="${repo}: $*"

exec perl -MFcntl=:flock -e '
  use strict;
  my ($lock, $info, $timeout_min, @cmd) = @ARGV;
  my $fh;
  unless (open($fh, ">>", $lock)) {
    print STDERR "heavy-lock: cannot open $lock ($!); running without the queue.\n";
    exec { $cmd[0] } @cmd or die "heavy-lock: cannot run $cmd[0]: $!\n";
  }
  unless (flock($fh, LOCK_EX | LOCK_NB)) {
    my $start = time;
    my $said = 0;
    while (1) {
      if (time - $said >= 60) {
        my $who = "another run";
        if (open(my $ih, "<", $info)) {
          my $line = <$ih> // "";
          close $ih;
          chomp $line;
          my ($since, $label) = split /\t/, $line, 2;
          if ($label) {
            my $mins = int((time - ($since || time)) / 60);
            $who = "$label (running ${mins}m)";
          }
        }
        my $waited = int((time - $start) / 60);
        print STDERR "heavy-lock: waiting for $who; waited ${waited}m. HEAVY_LOCK=0 skips the queue.\n";
        $said = time;
      }
      last if flock($fh, LOCK_EX | LOCK_NB);
      if (time - $start > $timeout_min * 60) {
        print STDERR "heavy-lock: waited ${timeout_min}m; running anyway.\n";
        last;
      }
      sleep 2;
    }
  }
  if (open(my $ih, ">", $info)) {
    print $ih time . "\t$ENV{HEAVY_LOCK_LABEL}\n";
    close $ih;
  }
  my $rc = system { $cmd[0] } @cmd;
  if ($rc == -1) {
    print STDERR "heavy-lock: cannot run $cmd[0]: $!\n";
    exit 127;
  }
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
' "$dir/heavy.lock" "$dir/heavy.info" "${HEAVY_LOCK_TIMEOUT:-45}" "$@"
