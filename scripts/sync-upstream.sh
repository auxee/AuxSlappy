#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/sync-upstream.sh [--check | --dry-run | --no-push] [--rebuild]

  --check     fetch upstream and report; exit 10 when an update is waiting
  --dry-run   replay, restore, build and package in the work folder; move and push nothing
  --no-push   like a full run, but stop after moving local main
  --rebuild   build again even when the packaged zip is current

Environment:
  GITHUB_TOKEN          needed for a full run, never printed
  AUXSLAPPY_REPO        GitHub repo for main and the release (auxee/AuxSlappy)
  AUXSLAPPY_FEED_DIR    AuxDalamudRepo checkout (../AuxDalamudRepo), empty to skip the feed
  AUXSLAPPY_STATE       work, cache and output folder (~/.local/state/auxslappy-sync)
  AUXSLAPPY_UPSTREAM    upstream remote name (upstream)
  AUXSLAPPY_ORIGIN      our remote name (origin)
  DALAMUD_HOME          folder with Dalamud.dll
  DOTNET                dotnet command (dotnet)
EOF
}

log() { printf '==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die() { local code=$1; shift; printf 'sync failed: %s\n' "$*" >&2; exit "$code"; }

git_auth() {
  git -c credential.helper= \
      -c 'credential.helper=!f() { test "$1" = get || exit 0; echo username=x-access-token; echo "password=$GITHUB_TOKEN"; }; f' \
      "$@"
}

csproj_version() {
  git -C "$REPO" show "$1:source/GrabbySlappy.csproj" 2>/dev/null | sed -n 's:.*<Version>\([^<]*\)</Version>.*:\1:p' | head -1
}

file_at() {
  git -C "$REPO" show "$1:$2" 2>/dev/null | tr -d ' \r\n'
}

stable_target() {
  local commit
  while read -r commit; do
    local released built
    released=$(file_at "$commit" version.txt)
    built=$(csproj_version "$commit")
    if [ -n "$released" ] && [ "$released" = "$built" ]; then
      printf '%s\n' "$commit"
      return 0
    fi
  done < <(git -C "$REPO" rev-list --first-parent --max-count=200 "$UPSTREAM/main")
  return 1
}

in_rebase() {
  local dir
  for dir in rebase-merge rebase-apply; do
    [ -d "$(git -C "$WORK" rev-parse --path-format=absolute --git-path "$dir")" ] && return 0
  done
  return 1
}

keep_ours() {
  local file=$1
  if git -C "$WORK" ls-files -u -- "$file" | awk '$3 == 3 { found = 1 } END { exit !found }'; then
    git -C "$WORK" checkout --theirs -- "$file"
    git -C "$WORK" add -- "$file"
  else
    git -C "$WORK" rm -q -- "$file"
  fi
}

replay() {
  local onto=$1 file
  if GIT_EDITOR=true git -C "$WORK" rebase --committer-date-is-author-date "$onto" >"$STATE/rebase.log" 2>&1; then
    return 0
  fi
  while in_rebase; do
    local blocked=()
    while IFS= read -r file; do
      case "$file" in
        README.md|.github/workflows/*) keep_ours "$file"; note "kept ours: $file" ;;
        *) blocked+=("$file") ;;
      esac
    done < <(git -C "$WORK" diff --name-only --diff-filter=U)
    if [ ${#blocked[@]} -gt 0 ]; then
      git -C "$WORK" rebase --abort || true
      die 2 "our commits do not apply cleanly on upstream $(git -C "$REPO" rev-parse --short "$onto"); conflicts in: ${blocked[*]}. Nothing was moved or pushed."
    fi
    if git -C "$WORK" diff --cached --quiet; then
      GIT_EDITOR=true git -C "$WORK" rebase --skip >>"$STATE/rebase.log" 2>&1 || true
    else
      GIT_EDITOR=true git -C "$WORK" rebase --continue >>"$STATE/rebase.log" 2>&1 || true
    fi
  done
  git -C "$WORK" diff --quiet HEAD || die 2 "the replay left changes behind; see $STATE/rebase.log"
}

check_fork() {
  local s="$WORK/source"
  [ -f "$s/EventFeed.cs" ] || die 2 "EventFeed.cs is gone after the replay"
  grep -q 'RegisterEventsIpc();' "$s/Ipc.cs" || die 2 "the IPC hook is gone from Ipc.cs"
  grep -q 'Step("event feed", UpdateEventFeed);' "$s/Plugin.cs" || die 2 "the update hook is gone from Plugin.cs"
  grep -q 'EventFeedNote(' "$s/Toys.cs" || die 2 "the toy hook is gone from Toys.cs"
  grep -q '<AssemblyName>AuxSlappy</AssemblyName>' "$s/GrabbySlappy.csproj" || die 2 "the AuxSlappy assembly name is gone"
  grep -q '"InternalName": "AuxSlappy"' "$s/AuxSlappy.json" || die 2 "the AuxSlappy manifest is gone"
  [ -f "$s/Directory.Build.targets" ] || die 2 "the AuxSlappy branding file is gone"
  if [ -n "$(git -C "$WORK" ls-files .github/workflows)" ]; then
    die 2 "upstream workflows are back in the replay ($(git -C "$WORK" ls-files .github/workflows | tr '\n' ' ')); they could publish over our release, so look at them first. Nothing was moved or pushed."
  fi
}

restore_assets() {
  local version=$1 commit=$2 cache="$STATE/official/$1"
  if [ -n "$(git -C "$WORK" ls-files source/Sounds source/LeashFiles source/HeartUi source/RpProps)" ]; then
    die 2 "upstream now tracks files in the restored folders; the restore rules need a look"
  fi
  if [ ! -f "$cache/GrabbySlappy.dll" ] || [ ! -f "$cache/GrabbySlappy.RpProps.zip" ]; then
    rm -rf "$cache"
    mkdir -p "$cache"
    if ! git -C "$REPO" show "$commit:latest.zip" >"$cache/latest.zip" 2>/dev/null; then
      log "downloading the official latest.zip"
      curl -fsSL --retry 3 -o "$cache/latest.zip" "https://github.com/CandyAppleUwU/SlappyGrabby/releases/download/latest/latest.zip"
    fi
    unzip -q -o -j "$cache/latest.zip" GrabbySlappy.dll GrabbySlappy.RpProps.zip GrabbySlappy.json -d "$cache"
    local official
    official=$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8-sig")); print(d.get("InternalName",""), d.get("AssemblyVersion",""))' "$cache/GrabbySlappy.json")
    case "$official" in
      "GrabbySlappy $version"|"GrabbySlappy $version".*) ;;
      *) rm -rf "$cache"; die 1 "the official latest.zip is not Slappy & Grabby $version (found: $official)" ;;
    esac
    rm -f "$cache/latest.zip"
  fi
  "$DOTNET" "$TOOL" restore "$cache/GrabbySlappy.dll" "$WORK/source" | sed 's/^/    /' || die 1 "the files could not be restored from the official build"
  rm -rf "$WORK/source/RpProps"
  mkdir -p "$WORK/source/RpProps"
  cp "$cache/GrabbySlappy.RpProps.zip" "$WORK/source/RpProps/GrabbySlappy.RpProps.zip"
}

build_tool() {
  local stamp="$STATE/tools/AssetRestore.sha"
  local want
  want=$(cat "$WORK/scripts/AssetRestore/Program.cs" "$WORK/scripts/AssetRestore/AssetRestore.csproj" | sha256sum | cut -d' ' -f1)
  if [ ! -f "$TOOL" ] || [ "$(cat "$stamp" 2>/dev/null)" != "$want" ]; then
    "$DOTNET" build "$WORK/scripts/AssetRestore/AssetRestore.csproj" -c Release -o "$STATE/tools/AssetRestore" --nologo -v q >"$STATE/tool-build.log" 2>&1 \
      || die 1 "the asset tool did not build; see $STATE/tool-build.log"
    printf '%s\n' "$want" >"$stamp"
  fi
}

prepare_work() {
  if [ ! -e "$WORK/.git" ]; then
    git -C "$REPO" worktree prune
    rm -rf "$WORK"
    git -C "$REPO" worktree add -q --detach "$WORK" main
  fi
  if in_rebase; then git -C "$WORK" rebase --abort || true; fi
  git -C "$WORK" checkout -q -f --detach main
  git -C "$WORK" reset -q --hard main
  git -C "$WORK" clean -q -ffdx -e source/Sounds/ -e source/LeashFiles/ -e source/HeartUi/ -e source/RpProps/
}

main() {
  local mode=full rebuild=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) mode=check ;;
      --dry-run) mode=dry ;;
      --no-push) mode=local ;;
      --rebuild) rebuild=1 ;;
      -h|--help) usage; exit 0 ;;
      *) usage >&2; exit 64 ;;
    esac
    shift
  done

  REPO=$(git -C "$(dirname "${BASH_SOURCE[0]}")/.." rev-parse --show-toplevel)
  UPSTREAM=${AUXSLAPPY_UPSTREAM:-upstream}
  ORIGIN=${AUXSLAPPY_ORIGIN:-origin}
  GH_REPO=${AUXSLAPPY_REPO:-auxee/AuxSlappy}
  FEED_DIR=${AUXSLAPPY_FEED_DIR-$REPO/../AuxDalamudRepo}
  STATE=${AUXSLAPPY_STATE:-${XDG_STATE_HOME:-$HOME/.local/state}/auxslappy-sync}
  DOTNET=${DOTNET:-dotnet}
  WORK="$STATE/work"
  TOOL="$STATE/tools/AssetRestore/AssetRestore.dll"
  export GIT_TERMINAL_PROMPT=0 DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
  export GIT_COMMITTER_NAME=auxee GIT_COMMITTER_EMAIL=24506971+auxee@users.noreply.github.com

  mkdir -p "$STATE"
  exec 9>"$STATE/lock"
  flock -n 9 || die 1 "another sync is running"

  git -C "$REPO" remote get-url "$UPSTREAM" >/dev/null 2>&1 || die 1 "no '$UPSTREAM' remote"
  local has_origin=0
  git -C "$REPO" remote get-url "$ORIGIN" >/dev/null 2>&1 && has_origin=1

  log "fetching $UPSTREAM"
  git -C "$REPO" fetch -q "$UPSTREAM" main
  if [ $has_origin = 1 ] && [ "$mode" != check ]; then
    if [ -n "${GITHUB_TOKEN:-}" ]; then git_auth -C "$REPO" fetch -q "$ORIGIN" || true; else git -C "$REPO" fetch -q "$ORIGIN" || true; fi
  fi

  local tip target upstream_version main_before base
  tip=$(git -C "$REPO" rev-parse "$UPSTREAM/main")
  target=$(stable_target) || die 1 "no upstream commit in the last 200 has version.txt matching the csproj version"
  upstream_version=$(file_at "$target" version.txt)
  main_before=$(git -C "$REPO" rev-parse main)
  base=$(git -C "$REPO" merge-base main "$target")
  note "upstream main $(git -C "$REPO" rev-parse --short "$tip"), release $(file_at "$tip" version.txt), testing $(file_at "$tip" testing-version.txt)"
  note "newest released upstream state $(git -C "$REPO" rev-parse --short "$target") ($upstream_version)"
  note "AuxSlappy main $(git -C "$REPO" rev-parse --short "$main_before") on upstream $(git -C "$REPO" rev-parse --short "$base") ($(file_at "$base" version.txt))"
  [ "$tip" = "$target" ] || note "upstream has newer commits that are not released yet; waiting for them"

  local need_replay=0
  [ "$base" = "$target" ] || need_replay=1

  if [ "$mode" = check ]; then
    local built=""
    [ -f "$STATE/out/commit" ] && built=$(cat "$STATE/out/commit")
    if [ $need_replay = 1 ]; then
      log "update waiting: Slappy & Grabby $(file_at "$base" version.txt) -> $upstream_version"
      exit 10
    fi
    if [ "$built" != "$main_before" ]; then
      log "main is current with upstream, but the last packaged build is not main"
      exit 10
    fi
    log "up to date"
    exit 0
  fi

  if [ "$mode" != dry ]; then
    git -C "$REPO" diff --quiet HEAD -- || die 1 "the AuxSlappy checkout has uncommitted changes"
  fi

  log "preparing the work folder"
  prepare_work
  if [ $need_replay = 1 ]; then
    log "replaying our commits onto upstream $upstream_version"
    replay "$target"
  fi
  check_fork
  git -C "$WORK" submodule -q sync --recursive
  git -C "$WORK" submodule update -q --init --recursive
  local result
  result=$(git -C "$WORK" rev-parse HEAD)
  note "result $(git -C "$WORK" rev-parse --short "$result"): $(git -C "$WORK" rev-list --count "$target..$result") commits on upstream $upstream_version"

  local out="$STATE/out" zip version
  zip="$out/AuxSlappy.zip"
  mkdir -p "$out"
  if [ $rebuild = 1 ] || [ ! -f "$zip" ] || [ "$(cat "$out/commit" 2>/dev/null)" != "$result" ]; then
    [ -n "${DALAMUD_HOME:-}" ] && [ -f "${DALAMUD_HOME%/}/Dalamud.dll" ] || die 1 "DALAMUD_HOME does not point at the Dalamud files"
    export DALAMUD_HOME="${DALAMUD_HOME%/}/"
    build_tool
    log "restoring the files the published source leaves out"
    restore_assets "$upstream_version" "$target"
    log "building Release"
    rm -rf "$WORK/source/bin" "$WORK/source/obj"
    "$DOTNET" build "$WORK/source/GrabbySlappy.csproj" -c Release -p:EnableWindowsTargeting=true --nologo >"$STATE/build.log" 2>&1 \
      || { tail -n 20 "$STATE/build.log" >&2; die 1 "the build failed; see $STATE/build.log. Nothing was moved or pushed."; }
    grep -E '^ +[0-9]+ (Warning|Error)\(s\)' "$STATE/build.log" | sed 's/^ */    /' || true
    log "checking resources against the official build"
    "$DOTNET" "$TOOL" compare "$STATE/official/$upstream_version/GrabbySlappy.dll" "$WORK/source/bin/Release/AuxSlappy.dll" | tail -n 30 | sed 's/^/    /' \
      || die 1 "our build is missing resources the official build has. Nothing was moved or pushed."
    rm -f "$out/commit"
    cp "$WORK/source/bin/Release/AuxSlappy/latest.zip" "$zip.tmp"
    mv "$zip.tmp" "$zip"
    printf '%s\n' "$result" >"$out/commit"
    printf '%s\n' "$upstream_version" >"$out/upstream-version"
  else
    log "the packaged zip is already this build"
  fi
  version=$(python3 -I "$WORK/scripts/publish.py" manifest --zip "$zip") || die 1 "the packaged zip is not a valid AuxSlappy build"
  note "AuxSlappy.zip: $version, $(stat -c %s "$zip") bytes, sha256 $(sha256sum "$zip" | cut -c1-16)"

  if [ "$mode" = dry ]; then
    log "dry run: nothing moved or pushed"
    [ "$main_before" = "$result" ] || note "would move main $(git -C "$REPO" rev-parse --short "$main_before") -> $(git -C "$REPO" rev-parse --short "$result")"
    note "would push main to $ORIGIN ($GH_REPO), upload AuxSlappy.zip to release 'latest' and list $version in the feed"
    if [ -n "$FEED_DIR" ] && [ -f "$FEED_DIR/repo.json" ]; then
      python3 -I "$WORK/scripts/publish.py" feed --file "$FEED_DIR/repo.json" --version "$version" --dry-run | sed 's/^/    /' || note "the feed has no AuxSlappy entry yet"
    fi
    exit 0
  fi

  if [ "$main_before" != "$result" ]; then
    [ "$(git -C "$REPO" rev-parse main)" = "$main_before" ] || die 1 "main moved during the sync"
    git -C "$REPO" update-ref "refs/auxslappy/before-sync" "$main_before"
    if [ "$(git -C "$REPO" symbolic-ref -q HEAD || true)" = refs/heads/main ]; then
      git -C "$REPO" reset -q --keep "$result"
      git -C "$REPO" submodule -q sync --recursive
      git -C "$REPO" submodule update -q --init --recursive
    else
      git -C "$REPO" update-ref refs/heads/main "$result" "$main_before"
    fi
    log "moved main to $(git -C "$REPO" rev-parse --short "$result") (the old main is kept as refs/auxslappy/before-sync)"
  fi

  if [ "$mode" = local ]; then
    log "--no-push: stopping before anything leaves this machine"
    exit 0
  fi

  [ $has_origin = 1 ] || die 1 "no '$ORIGIN' remote yet; add it, then run again"
  [ -n "${GITHUB_TOKEN:-}" ] || die 1 "GITHUB_TOKEN is not set"

  local remote_main
  remote_main=$(git -C "$REPO" rev-parse -q --verify "refs/remotes/$ORIGIN/main" || true)
  if [ "$remote_main" = "$result" ]; then
    log "$ORIGIN main is already up to date"
  else
    log "pushing main"
    if [ -n "$remote_main" ]; then
      git_auth -C "$REPO" push -q --force-with-lease="main:$remote_main" "$ORIGIN" "$result:refs/heads/main"
    else
      git_auth -C "$REPO" push -q "$ORIGIN" "$result:refs/heads/main"
    fi
    git -C "$REPO" update-ref "refs/remotes/$ORIGIN/main" "$result"
  fi

  log "updating the GitHub release"
  python3 -I "$WORK/scripts/publish.py" release --repo "$GH_REPO" --zip "$zip" --version "$version" --upstream-version "$upstream_version" --commit "$result" | sed 's/^/    /' \
    || die 1 "the release upload failed; run again to retry"

  if [ -n "$FEED_DIR" ]; then
    [ -f "$FEED_DIR/repo.json" ] || die 1 "no repo.json in $FEED_DIR"
    log "updating the feed"
    git -C "$FEED_DIR" diff --quiet HEAD -- || die 1 "the feed checkout has uncommitted changes"
    git_auth -C "$FEED_DIR" pull -q --ff-only
    local code=0 said
    said=$(python3 -I "$WORK/scripts/publish.py" feed --file "$FEED_DIR/repo.json" --version "$version" 2>&1) || code=$?
    note "$said"
    case "$code" in
      0) ;;
      10)
        git -C "$FEED_DIR" -c user.name=auxee -c user.email=24506971+auxee@users.noreply.github.com commit -q -m "Update AuxSlappy to $version" repo.json
        git_auth -C "$FEED_DIR" push -q
        ;;
      *) die 1 "the feed could not be updated" ;;
    esac
  fi
  log "done: AuxSlappy $version on Slappy & Grabby $upstream_version"
}

main "$@"
exit $?
