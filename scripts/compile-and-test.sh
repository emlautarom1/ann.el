#!/usr/bin/env bash
# Byte-compile, checkdoc and run the ERT suite.
#
# Plain mode: prints output, exits non-zero on failure.
# --hook mode: used as a Claude Code `Stop` hook; on failure it exits 2 so the
# session is blocked from finishing until the build is green again.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

hook=0
[[ "${1:-}" == "--hook" ]] && hook=1

out=$(make compile lint test 2>&1)
status=$?

if [[ $status -ne 0 ]]; then
  echo "$out" >&2
  if [[ $hook -eq 1 ]]; then
    echo "ann.el: compile/lint/test FAILED -- fix before finishing." >&2
    exit 2
  fi
  exit 1
fi

[[ $hook -eq 0 ]] && echo "$out"
exit 0
