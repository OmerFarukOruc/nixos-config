#!/usr/bin/env bash
if root=$(git rev-parse --show-toplevel 2>/dev/null); then
  venv_ty=$root/.devenv/state/venv/bin/ty
  tracked=0
  git -C "$root" ls-files --error-unmatch -- "$venv_ty" >/dev/null 2>&1 || tracked=$?
  if [ "$tracked" -eq 1 ] && [ -f "$venv_ty" ] && [ -x "$venv_ty" ] && [ "$(realpath -- "$venv_ty")" = "$venv_ty" ]; then
    exec "$venv_ty" "$@"
  fi
fi
exec ty "$@"
