#!/bin/sh
# resign.sh: keeps the phone app signed and up to date on a free Apple account, whose signing lasts 7 days.
# On a Mac with Xcode it builds the app again, which gets a new 7-day profile from Apple, and installs it on the phone.
#
#   resign.sh run [--force]    what the launchd agent runs every hour; does nothing unless something is due
#   resign.sh status           what is on the phone, when it runs out, what the last run did
#   resign.sh install-agent    writes the LaunchAgent (local.herdr-voice.resign) and loads it
#   resign.sh remove-agent     unloads it and moves its file to the Trash
#
# Settings: ~/.config/herdr-voice/resign.conf ($HERDR_VOICE_RESIGN_CONF), lines of `key = value`; see README.md.
# State (its own clone of the repository in src/, the log, what it last installed):
# ~/.local/state/herdr-voice-resign ($HERDR_VOICE_RESIGN_STATE). Build products:
# ~/Library/Caches/herdr-voice-build/resign ($HERDR_VOICE_RESIGN_BUILD). Nothing is deleted: what it replaces goes to
# the Trash. It never asks for a password and holds no secret: the signing identity and the Apple account are Xcode's,
# in the login keychain of the account it runs in.
set -eu

# Everything is in main, so the whole file is read before any of it runs: a run may update the clone this file is in.
main() {
  conf=${HERDR_VOICE_RESIGN_CONF:-$HOME/.config/herdr-voice/resign.conf}
  state=${HERDR_VOICE_RESIGN_STATE:-$HOME/.local/state/herdr-voice-resign}
  build=${HERDR_VOICE_RESIGN_BUILD:-$HOME/Library/Caches/herdr-voice-build/resign}
  label=local.herdr-voice.resign
  plist="$HOME/Library/LaunchAgents/$label.plist"
  src="$state/src"

  cmd=${1:-}
  [ $# -gt 0 ] && shift
  case "$cmd" in
    run) run "$@";;
    status) status;;
    install-agent) install_agent;;
    remove-agent) remove_agent;;
    *) echo "usage: resign.sh run [--force] | status | install-agent | remove-agent" >&2; exit 2;;
  esac
}

# get <file> <key> [default]: the value of the last `key = value` line
get() {
  v=
  if [ -f "$1" ]; then
    v=$(sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" | tail -1 | sed 's/[[:space:]]*$//')
  fi
  if [ -n "$v" ]; then printf '%s\n' "$v"; else printf '%s\n' "${3:-}"; fi
}

# set_state <key> <value>
set_state() {
  mkdir -p "$state"
  { [ ! -f "$state/state" ] || grep -v "^$1 = " "$state/state" || true; printf '%s = %s\n' "$1" "$2"; } >"$state/state.new"
  mv "$state/state.new" "$state/state"
}

note() {
  mkdir -p "$state"
  if [ -f "$state/log" ] && [ "$(wc -c <"$state/log")" -gt 524288 ]; then mv "$state/log" "$state/log.1"; fi
  printf '%s %s\n' "$(/bin/date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$state/log"
}

# stop <text>: a run that did not finish; the next hourly run tries again
stop() {
  note "stopped: $*"
  set_state last_result "stopped: $*"
  set_state last_run "$(/bin/date +%s)"
  exit 1
}

settings() {
  [ -f "$conf" ] || { echo "resign.sh: no settings file at $conf (see README.md)" >&2; exit 2; }
  team=$(get "$conf" team)
  bundle=$(get "$conf" bundle)
  device=$(get "$conf" device)
  repo=$(get "$conf" repo https://github.com/TheRealHaoLiu/herdr-voice.git)
  ref=$(get "$conf" ref origin/main)
  configuration=$(get "$conf" configuration Debug)
  renew_days=$(get "$conf" renew_days 4)
  hours=$(get "$conf" hours 3-5)
  follow=$(get "$conf" follow yes)
  xcode=$(get "$conf" xcode)
  for k in team bundle device; do
    eval "v=\$$k"
    [ -n "$v" ] || { echo "resign.sh: $conf has no '$k'" >&2; exit 2; }
  done
  # A Mac whose chosen developer folder is the command line tools still has its Xcode used.
  if [ -z "$xcode" ] && [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
    case "$(xcode-select -p 2>/dev/null || true)" in */Xcode*.app/*) ;; *) xcode=/Applications/Xcode.app;; esac
  fi
  if [ -n "$xcode" ]; then export DEVELOPER_DIR="$xcode/Contents/Developer"; fi
}

# in_hours: is this hour one of the hours a renewal is kept to (`3-5`, or `any`)
in_hours() {
  [ "$hours" != any ] || return 0
  h=$(/bin/date +%H); h=${h#0}
  [ "$h" -ge "${hours%-*}" ] && [ "$h" -le "${hours#*-}" ]
}

# profile_value <profile> <key path>
profile_value() {
  security cms -D -i "$1" >"$state/profile.plist" 2>/dev/null || return 1
  plutil -extract "$2" raw -o - "$state/profile.plist"
}

# when <seconds since 1970>: as a date
when() { /bin/date -r "$1" '+%a %d %b %H:%M'; }

# new_commits: has `ref` moved to a commit that changes the app, since the one on the phone
new_commits() {
  [ "$follow" = yes ] && [ -d "$src/.git" ] || return 1
  on_phone=$(get "$state/state" installed_commit)
  [ -n "$on_phone" ] || return 1
  git -C "$src" fetch --quiet origin 2>/dev/null || return 1
  [ "$(git -C "$src" rev-parse --short "$ref" 2>/dev/null)" != "$on_phone" ] || return 1
  # only what goes into the app: the phone app itself, and the host files and program descriptions it carries
  if git -C "$src" diff --quiet "$on_phone" "$ref" -- ios/App ios/Core ios/tour.md host/say host/hear host/instruction programs \
       2>/dev/null; then return 1; fi
  return 0
}

run() {
  force=no
  [ "${1:-}" != --force ] || force=yes
  settings
  mkdir -p "$state" "$build"

  now=$(/bin/date +%s)
  expires=$(get "$state/state" profile_expires 0)
  if [ "$force" = yes ]; then reason="asked for"
  elif [ "$expires" = 0 ]; then reason="the first run"
  elif [ "$now" -ge "$expires" ]; then reason="the profile ran out $(when "$expires")"
  elif [ "$now" -ge $((expires - (7 - renew_days) * 86400)) ] && { in_hours || [ $((expires - now)) -lt 86400 ]; }; then
    reason="the profile runs out $(when "$expires")"
  elif new_commits; then reason="$ref has a newer app"
  else exit 0
  fi

  # one run at a time; a lock left by a run that died is dropped after three hours
  if ! mkdir "$state/lock" 2>/dev/null; then
    [ -n "$(find "$state/lock" -maxdepth 0 -mmin +180 2>/dev/null)" ] || exit 0
    rmdir "$state/lock"; mkdir "$state/lock"
  fi
  trap 'rmdir "$state/lock" 2>/dev/null || true' EXIT
  note "due: $reason"

  command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1 || stop "no Xcode on this Mac"
  line=$(xcrun devicectl list devices 2>/dev/null | grep -F -- "$device" | head -1 || true)
  case "$line" in
    "") stop "this Mac has no phone '$device' paired";;
    *unavailable*) stop "the phone is not reachable from this Mac now";;
  esac

  if [ ! -d "$src/.git" ]; then
    git clone --quiet "$repo" "$src" || stop "could not clone $repo"
  fi
  git -C "$src" fetch --quiet origin || stop "could not fetch from $repo"
  git -C "$src" checkout --quiet --detach "$ref" || stop "could not check out $ref in $src"
  commit=$(git -C "$src" rev-parse --short HEAD)
  printf 'DEVELOPMENT_TEAM = %s\nPRODUCT_BUNDLE_IDENTIFIER = %s\n' "$team" "$bundle" >"$src/ios/App/Local.xcconfig"

  # Xcode keeps a profile until it has run out. Without its copies it asks Apple, and Apple makes a new one each time.
  trash="$HOME/.Trash/herdr-voice-resign-$(/bin/date +%Y%m%d-%H%M%S)"
  for p in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision; do
    [ -e "$p" ] || continue
    id=$(profile_value "$p" Entitlements.application-identifier 2>/dev/null || true)
    case "$id" in
      "$team.$bundle"|"$team.$bundle".*) mkdir -p "$trash"; mv "$p" "$trash/";;
    esac
  done

  app="$build/dd/Build/Products/$configuration-iphoneos/HerdrVoice.app"
  if [ -e "$app" ]; then mkdir -p "$trash"; mv "$app" "$trash/"; fi
  note "building $commit ($configuration)"
  xcodebuild -project "$src/ios/App/HerdrVoice.xcodeproj" -scheme HerdrVoice -configuration "$configuration" \
    -destination generic/platform=iOS -derivedDataPath "$build/dd" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration build >"$state/build.log" 2>&1 ||
    stop "the build failed; see $state/build.log"
  [ -f "$app/embedded.mobileprovision" ] || stop "the build made no signed app at $app"
  sh "$src/ios/tools/check-app.sh" "$app" >"$state/check.log" 2>&1 || stop "the built app failed check-app.sh; see $state/check.log"

  iso=$(profile_value "$app/embedded.mobileprovision" ExpirationDate) || stop "could not read the new profile"
  new_expires=$(/bin/date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$iso" +%s) || stop "could not read the new profile's date ($iso)"

  note "installing on the phone (the profile runs out $(when "$new_expires"))"
  xcrun devicectl device install app --device "$device" "$app" >"$state/install.log" 2>&1 ||
    stop "the install failed; see $state/install.log"
  set_state profile_expires "$new_expires"
  set_state installed_commit "$commit"
  set_state installed_at "$now"
  set_state last_run "$now"
  set_state last_result "installed $commit; it runs out $(when "$new_expires")"
  note "installed $commit; it runs out $(when "$new_expires")"
}

status() {
  if [ ! -f "$state/state" ]; then echo "Nothing has been installed by resign.sh on this Mac yet."
  else
    now=$(/bin/date +%s)
    expires=$(get "$state/state" profile_expires 0)
    if [ "$expires" != 0 ]; then
      echo "On the phone: $(get "$state/state" installed_commit '?'), installed $(when "$(get "$state/state" installed_at 0)")."
      if [ "$now" -ge "$expires" ]; then echo "Its profile RAN OUT $(when "$expires")."
      else echo "Its profile runs out $(when "$expires") (in $(((expires - now) / 3600)) hours)."; fi
    fi
    last=$(get "$state/state" last_run 0)
    [ "$last" = 0 ] || echo "Last run $(when "$last"): $(get "$state/state" last_result)"
  fi
  if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then echo "The hourly agent is loaded."
  else echo "The hourly agent is not loaded."; fi
}

install_agent() {
  script="$src/ios/tools/resign/resign.sh"
  [ -f "$script" ] || { echo "resign.sh: no clone at $src yet; run 'resign.sh run' once first" >&2; exit 2; }
  mkdir -p "$HOME/Library/LaunchAgents"
  remove_agent quiet
  cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>/bin/sh</string><string>$script</string><string>run</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HERDR_VOICE_RESIGN_CONF</key><string>$conf</string>
    <key>HERDR_VOICE_RESIGN_STATE</key><string>$state</string>
    <key>HERDR_VOICE_RESIGN_BUILD</key><string>$build</string>
  </dict>
  <key>StartInterval</key><integer>3600</integer>
  <key>RunAtLoad</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>$state/agent.err</string>
</dict>
</plist>
EOF
  plutil -lint "$plist" >/dev/null
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Loaded $label: it runs $script every hour, in this account's login session."
}

remove_agent() {
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  if [ -e "$plist" ]; then
    t="$HOME/.Trash/herdr-voice-resign-$(/bin/date +%Y%m%d-%H%M%S)"
    mkdir -p "$t"; mv "$plist" "$t/"
    [ "${1:-}" = quiet ] || echo "Unloaded $label; its file is in $t."
  elif [ "${1:-}" != quiet ]; then echo "No $label on this Mac."
  fi
}

main "$@"
