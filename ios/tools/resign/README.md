# Keeping the phone app signed and up to date

With a free Apple account the app's signing lasts 7 days; after that the app no longer opens until it is built and
installed again. `resign.sh` does that by itself on a Mac with Xcode: it builds the app again, which gets a new 7-day
profile from Apple, and installs it on the phone. It also installs a newer app when the branch it follows gets one.
The phone's data stays: it is an install over the app that is there.

**Not run for real yet.** The script has only been run against stand-ins for Xcode, Apple and the phone. One part
was tried for real on 10 December 2026 (Xcode 27.2, a free account): with Xcode's stored copies of the app's profiles
moved away, `xcodebuild -allowProvisioningUpdates` got a profile made at that moment, good for 7 days, twice within
three minutes. So a renewal does not have to wait for the old profile to run out. See "Not tried" below.

## What the Mac needs, once

In the account the job will run in:

1. Xcode with the iOS platform, opened once so its licence and first-launch parts are in place.
2. The Apple account signed in under Xcode, Settings, Accounts, with an "Apple Development" identity in the login
   keychain. A free account holds two such certificates at most; a Mac that has built for the phone has one already.
3. The phone paired with this Mac and reachable (`xcrun devicectl list devices` shows it as `available (paired)` or
   `connected`).
4. The settings file `~/.config/herdr-voice/resign.conf`:

       team = ABCDE12345
       bundle = com.yourname.herdr-voice-ios
       device = <the phone's identifier or name, as `xcrun devicectl list devices` shows it>

   `team` and `bundle` are the two values of `ios/App/Local.xcconfig`; the bundle identifier has to be the one already
   on the phone, or the phone gets a second app. Other keys, each with a default:

   | Key | Default | What |
   |---|---|---|
   | `repo` | the GitHub repository | where the clone comes from; a folder on this Mac works too |
   | `ref` | `origin/main` | what is built |
   | `follow` | `yes` | install when `ref` gets a commit that changes the app; `no` builds only for a renewal |
   | `renew_days` | `4` | renew once the profile is this many days old |
   | `hours` | `3-5` | the hours a renewal is kept to, or `any` |
   | `configuration` | `Debug` | what Xcode's Run installs; or `Release` |
   | `xcode` | | the path of an Xcode.app, when it is not the chosen one |

Then, from a working copy:

    sh ios/tools/resign/resign.sh run --force      # makes the clone, builds, installs
    sh ios/tools/resign/resign.sh install-agent    # from then on, every hour
    sh ios/tools/resign/resign.sh status

The first run may bring up a keychain question about `codesign` and the identity (Always Allow).
`resign.sh remove-agent` stops the job.

## When it acts

The agent starts the script every hour, and nearly every time it finds nothing due and ends at once. It acts when:

- the profile it last installed has run out: at any hour;
- the profile is `renew_days` days old: only in the hours `hours`, so the app is not replaced under a conversation (an
  install closes the app), or at any hour once less than a day is left;
- `ref` has a commit that changes what goes into the app (`ios/App`, `ios/Core`, `ios/tour.md`, the host files and
  the program descriptions) since the commit on the phone: at any hour, within the hour;
- `run --force` is given.

A run that cannot finish (the phone is not reachable, no network, the build fails) says why in the log and the next
hourly run tries again. Before installing, the build is checked with `../check-app.sh`.

## What it builds

Its own clone in `~/.local/state/herdr-voice-resign/src`, never a working copy: each time it acts it fetches and checks
out `ref`. So **the phone gets whatever `ref` holds**, also when another build was put on the phone by hand in between:
that one stays until the next renewal or the next commit. Only one thing should keep the app signed: another tool that
installs its own stored copy every few days (Sideloadly) puts an old app back.

The job runs what the repository says to build, in the account it is loaded in, with that account's rights. Whoever
can push to `ref` can run code there.

## Where things are

| What | Where |
|---|---|
| settings | `~/.config/herdr-voice/resign.conf` |
| the clone, `log`, `state`, `build.log`, `install.log`, `check.log` | `~/.local/state/herdr-voice-resign/` |
| build products | `~/Library/Caches/herdr-voice-build/resign/` |
| the agent | `~/Library/LaunchAgents/local.herdr-voice.resign.plist` |

The agent is a LaunchAgent, not a daemon: the signing identity is in the login keychain, which is open only while the
account is logged in (in front or switched away from). After a restart nothing runs until that account logs in, and on
a laptop nothing runs while it sleeps.

## Not tried

- a whole run for real: the build under launchd, with the Apple account Xcode holds, and the install;
- `devicectl device install app` over the network to a locked phone on its charger at night;
- that the phone keeps its machines, keys and settings across installs made by two Macs' identities in turn (it did
  across one such change, from Xcode's to Sideloadly's, on 10 December 2026);
- nothing tells the person when runs keep failing: `resign.sh status` and the log have to be looked at.
