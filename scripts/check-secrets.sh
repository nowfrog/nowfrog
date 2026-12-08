#!/usr/bin/env bash
# Fails if the tree (or the staged files, with --staged) contains something that looks like a secret.
# The repo may become public at any time: nothing secret may ever be committed.
# A line ending with the marker "secrets-ok" is ignored (test fixtures only).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
if [ "${1:-}" = "--staged" ]; then
  files=$(git diff --cached --name-only --diff-filter=ACM)
else
  files=$(git ls-files --cached --others --exclude-standard)
fi
bad=0
for f in $files; do
  [ -f "$f" ] || continue
  case "$(basename "$f")" in
    CREDENTIALS*|.dev.vars|*.env|.env*) echo "secret-like file: $f"; bad=1; continue ;;
  esac
  case "$f" in scripts/check-secrets.sh) continue ;; esac
  if grep -nIE "(password|passwd|ftp_pass|secret|token)[\"']?\s*[:=]\s*[\"'][^\"'$\{<.*][^\"']{5,}[\"']|BEGIN (RSA|OPENSSH|EC) PRIVATE KEY|gh[pousr]_[A-Za-z0-9]{20,}" "$f" | grep -v "secrets-ok" ; then
    echo "  ^ in $f"; bad=1
  fi
done
exit $bad
