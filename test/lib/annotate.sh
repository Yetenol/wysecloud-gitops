#!/bin/bash
# Turn bats TAP output into GitHub Actions annotations.
#
# Reads TAP from the files given as arguments (or stdin when no arguments)
# and prints ::error:: workflow commands for failed tests and ::notice:: for
# skipped ones to stdout; the Actions runner converts them into annotations
# on the check run, visible on the PR's Checks tab. No token scopes needed.
#
# Best effort by design: unreadable input produces a ::warning:: and the
# script still exits 0, so it can never mask or fake the suite's exit code,
# which the calling step preserves separately (see test.yml).
#
# Usage: annotate.sh <tap.txt>...      or: bats -r test/ | annotate.sh

esc() {
  local s=$1
  s=${s//'%'/'%25'}
  s=${s//$'\r'/'%0D'}
  s=${s//$'\n'/'%0A'}
  printf '%s' "$s"
}

read_tap() {
  awk '
    function esc(s) {
      gsub(/%/, "%25", s); gsub(/\r/, "%0D", s); gsub(/\n/, "%0A", s)
      return s
    }
    function escp(s) {
      s = esc(s); gsub(/:/, "%3A", s); gsub(/,/, "%2C", s)
      return s
    }
    function relpath(f,   pwd) {
      pwd = ENVIRON["PWD"]
      if (pwd != "" && index(f, pwd "/") == 1)
        return substr(f, length(pwd) + 2)
      return f
    }
    # Emit the buffered failure, if any. File/line comments arrive after the
    # "not ok" line, so failures are emitted on the next test line or at END.
    function flush(   msg, p) {
      if (!pending) return
      msg = name (out != "" ? ": " out : "")
      p = ""
      if (file != "") {
        p = " file=" escp(relpath(file))
        if (lineno != "") p = p ",line=" escp(lineno)
      }
      printf "::error%s::%s\n", p, esc(substr(msg, 1, 1000))
      pending = 0
    }
    /^not ok [0-9]+ / {
      flush()
      total++; failed++; pending = 1
      name = $0; sub(/^not ok [0-9]+ /, "", name)
      sub(/ # in [0-9.]+ ms$/, "", name)   # timing directive, when present
      file = ""; lineno = ""; out = ""
      next
    }
    /^ok [0-9]+ / {
      flush()
      total++
      l = $0
      if (index(l, " # skip ")) {
        skipped++
        sub(/^ok [0-9]+ /, "", l)
        i = index(l, " # skip ")
        printf "::notice::%s\n", esc(substr(l, 1, i - 1) ": skipped: " substr(l, i + 8))
      }
      next
    }
    # file/line comment, plain form or the setup_file variant
    /^# .*in test file .+, line [0-9]+\)$/ {
      if (pending) {
        s = $0
        if (match(s, /, line [0-9]+\)$/))
          lineno = substr(s, RSTART + 7, RLENGTH - 8)
        sub(/^.*in test file /, "", s)
        sub(/, line [0-9]+\)$/, "", s)
        file = s
      }
      next
    }
    /^# / {
      if (pending) {
        s = $0; sub(/^# /, "", s); sub(/^[ \t]+/, "", s)
        if (s != "") out = (out == "" ? s : out " | " s)
      }
      next
    }
    END {
      flush()
      printf "::notice::%d tests, %d failed, %d skipped\n", total, failed, skipped
    }
  ' "$@"
}

if [ "$#" -eq 0 ]; then
  read_tap
else
  tap_files=()
  for f in "$@"; do
    if [ -r "$f" ]; then
      tap_files+=("$f")
    else
      printf '::warning::cannot read %s\n' "$(esc "$f")"
    fi
  done
  if [ "${#tap_files[@]}" -gt 0 ]; then
    read_tap "${tap_files[@]}"
  fi
fi
exit 0
