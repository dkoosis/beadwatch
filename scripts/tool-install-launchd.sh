#!/usr/bin/env bash
# tool-install-launchd.sh — author ~/Library/LaunchAgents/com.trixi.beadwatch.plist
# from discovered repos, load it, and retire com.trixi.bd-counts (bw-lr1).
#
# WHY: beadwatch replaces strand as the writer of counts.json (design:
# ~/Projects/kg/Project/beadwatch/specs/beadwatch-design.md, decision nug
# 477486825755).
#
# What it does, idempotent:
#   1. Authors com.trixi.beadwatch.plist: beadwatch with NO arguments, its
#      changed-only mode, every 120 s and at load. It has no WatchPaths: each
#      read takes bd's exclusive lock, and a run on every bead write made the
#      sessions writing beads wait. The counts are a convenience and may be two
#      minutes old; strand calls them stale after twice this interval.
#      EnvironmentVariables carry PATH (launchd's own has no homebrew or go bin
#      dir), BD_COUNTS_PROJECTS_DIR, and BD_COUNTS_EXTRA_REPOS when set.
#      beadwatch finds the repos itself.
#   2. Rewrites and reloads only when the plist's content would change.
#   3. Unloads and removes com.trixi.bd-counts.plist, the strand-era agent this
#      one replaces.
#   4. Refuses to touch either plist path if a file already sits there with a
#      Label that isn't the one this script owns for that path — a foreign
#      file at either path is not ours to overwrite or delete.
#
# Usage:
#   bash scripts/tool-install-launchd.sh            # install / repair
#   bash scripts/tool-install-launchd.sh --check     # report only; exit 1 if anything to do
#
# ‡ HOME is read via the environment, never hardcoded, so a test can run this
# against a scratch HOME. launchctl is invoked by bare name (resolved through
# PATH), never by an absolute path, so a test can stub it there.
set -euo pipefail

HOME_DIR="${HOME:?HOME must be set}"
PROJECTS_DIR="${BD_COUNTS_PROJECTS_DIR:-$HOME_DIR/Projects}"
EXTRA_REPOS_RAW="${BD_COUNTS_EXTRA_REPOS:-}"
LAUNCH_AGENTS_DIR="$HOME_DIR/Library/LaunchAgents"
NEW_LABEL="com.trixi.beadwatch"
OLD_LABEL="com.trixi.bd-counts"
NEW_PLIST="$LAUNCH_AGENTS_DIR/$NEW_LABEL.plist"
OLD_PLIST="$LAUNCH_AGENTS_DIR/$OLD_LABEL.plist"
# Go installs to GOBIN when it is set, and only otherwise to $HOME/go/bin. dk's
# second laptop sets GOBIN=/usr/local/bin (dotfiles 432305a converged user-
# installed utilities there), so a hardcoded ~/go/bin names a binary that is not
# on that machine — and launchd then fails silently every run, leaving
# counts.json unwritten with nothing on screen to say why (bw-q62). `go` can be
# absent from a stripped PATH, so both legs fall back.
GOBIN_DIR="$(command -v go >/dev/null 2>&1 && go env GOBIN 2>/dev/null || true)"
[ -n "$GOBIN_DIR" ] || GOBIN_DIR="$HOME_DIR/go/bin"
BEADWATCH_BIN="$GOBIN_DIR/beadwatch"
LOG_PATH="$HOME_DIR/.cache/cc-dashboard/beadwatch.log"
UID_NUM="$(id -u)"
# launchd's own PATH is /usr/bin:/bin:/usr/sbin:/sbin — bd lives at
# /opt/homebrew/bin/bd, so beadwatch cannot find it without this. $HOME_DIR is
# expanded here, at write time, into a literal path — not left as "$HOME" for
# launchd to expand, since launchd does not expand it.
AGENT_PATH="/opt/homebrew/bin:/usr/local/bin:$HOME_DIR/go/bin:/usr/bin:/bin"
# A GOBIN outside that list would leave the agent unable to reach its own
# binary's siblings. Prepend it only when it is not already covered, so the
# common empty-GOBIN case writes the same string it always did.
case ":$AGENT_PATH:" in
  *":$GOBIN_DIR:"*) ;;
  *) AGENT_PATH="$GOBIN_DIR:$AGENT_PATH" ;;
esac

CHECK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    *) echo "tool-install-launchd: unknown argument '$1'" >&2; exit 2 ;;
  esac
  shift
done

missing=0
ok()   { printf '  ✓ %s\n' "$1"; }
todo() { printf '  ✗ %s\n' "$1"; missing=$((missing+1)); }

command -v plutil    >/dev/null 2>&1 || { echo "tool-install-launchd: plutil required"    >&2; exit 2; }
command -v launchctl >/dev/null 2>&1 || { echo "tool-install-launchd: launchctl required" >&2; exit 2; }

# Refuse to author a plist naming a binary that is not there — that is the
# silent-every-run failure of bw-q62, and it costs nothing to catch here.
# --check is exempt: its job is to report what is missing, not to require it.
if [ "$CHECK" -eq 0 ] && [ ! -x "$BEADWATCH_BIN" ]; then
  echo "tool-install-launchd: no beadwatch binary at $BEADWATCH_BIN — run 'make install' first" >&2
  exit 2
fi

# plist_label <file> — the Label key, or empty if the file is absent/unreadable.
plist_label() {
  [ -f "$1" ] || return 0
  plutil -extract Label raw -o - "$1" 2>/dev/null || true
}

# build_new_plist — the exact bytes this script wants at $NEW_PLIST.
build_new_plist() {
  printf '<?xml version="1.0" encoding="UTF-8"?>\n'
  printf '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
  printf '<plist version="1.0">\n<dict>\n'
  printf '    <key>Label</key>\n    <string>%s</string>\n' "$NEW_LABEL"
  printf '    <key>ProgramArguments</key>\n    <array>\n'
  printf '        <string>%s</string>\n' "$BEADWATCH_BIN"
  printf '    </array>\n'
  printf '    <key>EnvironmentVariables</key>\n    <dict>\n'
  printf '        <key>PATH</key>\n        <string>%s</string>\n' "$AGENT_PATH"
  printf '        <key>BD_COUNTS_PROJECTS_DIR</key>\n        <string>%s</string>\n' "$PROJECTS_DIR"
  if [ -n "$EXTRA_REPOS_RAW" ]; then
    printf '        <key>BD_COUNTS_EXTRA_REPOS</key>\n        <string>%s</string>\n' "$EXTRA_REPOS_RAW"
  fi
  printf '    </dict>\n'
  printf '    <key>StartInterval</key>\n    <integer>120</integer>\n'
  printf '    <key>RunAtLoad</key>\n    <true/>\n'
  printf '    <key>StandardErrorPath</key>\n    <string>%s</string>\n' "$LOG_PATH"
  printf '</dict>\n</plist>\n'
}

desired="$(build_new_plist)"

# --- 1. com.trixi.beadwatch.plist --------------------------------------------
echo "$NEW_LABEL:"
label_now="$(plist_label "$NEW_PLIST")"
if [ -f "$NEW_PLIST" ] && [ -n "$label_now" ] && [ "$label_now" != "$NEW_LABEL" ]; then
  todo "$NEW_PLIST has Label '$label_now', not $NEW_LABEL — refusing to touch a file this script does not own"
  new_written=0
else
  current=""
  [ -f "$NEW_PLIST" ] && current="$(cat "$NEW_PLIST")"
  if [ "$current" = "$desired" ]; then
    ok "$NEW_PLIST current"
    new_written=0
  elif [ "$CHECK" -eq 1 ]; then
    todo "$NEW_PLIST missing or stale"
    new_written=0
  else
    mkdir -p "$LAUNCH_AGENTS_DIR" "$(dirname "$LOG_PATH")"
    printf '%s' "$desired" > "$NEW_PLIST"
    ok "$NEW_PLIST written"
    new_written=1
  fi
fi

if [ "$CHECK" -eq 0 ] && [ "${new_written:-0}" -eq 1 ]; then
  launchctl bootout "gui/$UID_NUM/$NEW_LABEL" >/dev/null 2>&1 || true
  launchctl bootstrap "gui/$UID_NUM" "$NEW_PLIST"
  ok "$NEW_LABEL loaded"
fi

# --- 2. retire com.trixi.bd-counts.plist -------------------------------------
echo "$OLD_LABEL (retiring):"
if [ ! -f "$OLD_PLIST" ]; then
  ok "$OLD_LABEL already retired"
else
  label_old="$(plist_label "$OLD_PLIST")"
  if [ -n "$label_old" ] && [ "$label_old" != "$OLD_LABEL" ]; then
    todo "$OLD_PLIST has Label '$label_old', not $OLD_LABEL — refusing to remove a file this script does not own"
  elif [ "$CHECK" -eq 1 ]; then
    todo "$OLD_PLIST still present — run without --check to retire it"
  else
    launchctl bootout "gui/$UID_NUM/$OLD_LABEL" >/dev/null 2>&1 || true
    rm -f "$OLD_PLIST"
    ok "$OLD_PLIST unloaded and removed"
  fi
fi

echo
if [ "$missing" -gt 0 ]; then
  printf '%d item(s) to do — run: bash scripts/tool-install-launchd.sh\n' "$missing"
  exit 1
fi
printf '%s installed; %s retired.\n' "$NEW_LABEL" "$OLD_LABEL"
exit 0
