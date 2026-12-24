# AuxSlappy

A Dalamud plugin. 18+ only.

AuxSlappy is our build of [Slappy & Grabby](https://github.com/CandyAppleUwU/SlappyGrabby) by CandyApple. All of the plugin is CandyApple's work. This fork only adds an action feed so [AuxPulse](https://github.com/auxee/AuxPulse) can react to what happens in Slappy & Grabby, and it is rebuilt on every official release.

## What the fork adds

- An IPC function, `GrabbySlappy.Events.Poll`, that other plugins can call with the last sequence number they have seen. It returns a JSON list of recent actions that involve you: slaps (`slap`, `start`), kisses (`kiss`, `start` and `stop`) and DPS impacts (`dps`, `tick`).
- The code is in `source/EventFeed.cs`, plus one-line hooks in `source/Ipc.cs`, `source/Plugin.cs` and `source/Toys.cs`.
- The plugin is listed as **AuxSlappy** (author "Auxie, CandyApple"). Commands (`/slappy`), settings, sync codes and the `GrabbySlappy.*` IPC names are unchanged. Because the name is different, AuxSlappy keeps its own settings, separate from the official plugin's.

## Install

Turn off or uninstall the official Slappy & Grabby first. Only have one of the two loaded at a time.

In game: `/xlsettings` → **Experimental** → **Custom Plugin Repositories**, add

```
https://raw.githubusercontent.com/auxee/AuxDalamudRepo/main/repo.json
```

save, then find **AuxSlappy** in `/xlplugins`. Release zips are on the [Releases](https://github.com/auxee/AuxSlappy/releases) page.

Settings: `/slappy`

The official plugin is still installed from CandyApple's own repo: `https://raw.githubusercontent.com/CandyAppleUwU/SlappyGrabby/main/repo.json`.

## Source and licence

Source code: [`source/`](source), GPL-3.0 (see [LICENSE](LICENSE)), the same licence as the original. Original source: [CandyAppleUwU/SlappyGrabby](https://github.com/CandyAppleUwU/SlappyGrabby). It draws with [Aftertouch](https://github.com/AdysonLN/Aftertouch) by AdysonLN and uses [Ape](https://github.com/link-0402/AnatomyPhysicsPosingEngine), both submodules: clone with `--recurse-submodules`.

The published source leaves out the sound, leash, heart icon and prop files. They are not in this repo either. `scripts/sync-upstream.sh` takes them from the official `latest.zip` before building.

## Keeping up with upstream

`scripts/sync-upstream.sh` keeps AuxSlappy in step with the official releases:

1. Fetches `upstream` (CandyAppleUwU/SlappyGrabby) and reads its `version.txt`.
2. Replays our commits on top of the new upstream `main` in a separate work folder. Where both sides changed the same lines of `README.md` or a file in `.github/workflows/`, ours wins. Any other conflict, or an upstream workflow file that would run in this repo, stops the run without moving or pushing anything.
3. Restores the missing files from the official `latest.zip` and checks that our build has every resource the official one has.
4. Builds Release and packages `AuxSlappy.zip`.
5. Moves `main`, pushes it, uploads `AuxSlappy.zip` to the GitHub release `latest` and updates the AuxSlappy entry in `AuxDalamudRepo/repo.json`.

```
scripts/sync-upstream.sh --check      # report only, exit 10 when an update is waiting
scripts/sync-upstream.sh --dry-run    # everything locally, nothing moved or pushed
scripts/sync-upstream.sh --no-push    # also move local main, but push and upload nothing
scripts/sync-upstream.sh              # full run
```

Each step is skipped when it is already done, so a run that stopped halfway can be started again. It needs git, curl, unzip, python3, the .NET 10 SDK and the Dalamud files (`DALAMUD_HOME`). A full run needs `GITHUB_TOKEN` in the environment with write access to `auxee/AuxSlappy` and `auxee/AuxDalamudRepo`; it is never written to disk or printed. Other settings: `AUXSLAPPY_REPO` (default `auxee/AuxSlappy`), `AUXSLAPPY_FEED_DIR` (default `../AuxDalamudRepo`), `AUXSLAPPY_STATE` (default `~/.local/state/auxslappy-sync`).

`scripts/systemd/` has a service and a timer that run it every 6 hours. Copy `scripts/systemd/auxslappy-sync.env.example` to `/etc/auxslappy-sync.env` (owner root, mode 600) and fill it in, then:

```
sudo cp scripts/systemd/auxslappy-sync.service scripts/systemd/auxslappy-sync.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now auxslappy-sync.timer
```

## Credits

Slappy & Grabby: [CandyApple](https://github.com/CandyAppleUwU/SlappyGrabby).

Shutter sound: ["Camera Shutter, Fast, A.wav"](https://freesound.org/people/InspectorJ/sounds/360329/) by InspectorJ ([www.jshaw.co.uk](https://www.jshaw.co.uk)) of Freesound.org, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Trimmed, made mono, and its volume changed.
