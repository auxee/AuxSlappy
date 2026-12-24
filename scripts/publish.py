import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.github.com"
UPLOADS = "https://uploads.github.com"
TAG = "latest"
ASSET = "AuxSlappy.zip"


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(f"GitHub answered {status}: {message}")
        self.status = status


def token():
    value = os.environ.get("GITHUB_TOKEN", "")
    if not value:
        raise SystemExit("GITHUB_TOKEN is not set")
    return value


def call(method, url, body=None, data=None, content_type="application/json"):
    headers = {
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token()}",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "auxslappy-sync",
    }
    if body is not None:
        data = json.dumps(body).encode()
    if data is not None:
        headers["Content-Type"] = content_type
    request = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=600) as response:
            raw = response.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as error:
        try:
            message = json.loads(error.read()).get("message", "")
        except Exception:
            message = ""
        raise ApiError(error.code, message) from None


def release_body(version, upstream_version, commit):
    return (
        f"AuxSlappy {version}, built from Slappy & Grabby {upstream_version} by CandyApple "
        f"(https://github.com/CandyAppleUwU/SlappyGrabby) with the AuxSlappy action feed.\n\n"
        f"commit: {commit}"
    )


def find_release(repo):
    try:
        return call("GET", f"{API}/repos/{repo}/releases/tags/{TAG}")
    except ApiError as error:
        if error.status == 404:
            return None
        raise


def point_tag(repo, commit):
    try:
        call("PATCH", f"{API}/repos/{repo}/git/refs/tags/{TAG}", {"sha": commit, "force": True})
    except ApiError as error:
        if error.status not in (404, 422):
            raise
        call("POST", f"{API}/repos/{repo}/git/refs", {"ref": f"refs/tags/{TAG}", "sha": commit})


def release(args):
    size = os.path.getsize(args.zip)
    current = find_release(args.repo)
    body = release_body(args.version, args.upstream_version, args.commit)
    if current is not None:
        assets = [a for a in current.get("assets", []) if a.get("name") == ASSET]
        if f"commit: {args.commit}" in (current.get("body") or "") and any(a.get("size") == size and a.get("state") == "uploaded" for a in assets):
            print(f"release {TAG} already has {ASSET} for {args.commit[:12]}")
            return 0
    if args.dry_run:
        print(f"would point tag {TAG} at {args.commit[:12]} and upload {ASSET} ({size} bytes) to {args.repo}")
        return 0
    point_tag(args.repo, args.commit)
    if current is None:
        current = call("POST", f"{API}/repos/{args.repo}/releases", {
            "tag_name": TAG,
            "name": "AuxSlappy",
            "body": body,
            "make_latest": "true",
        })
    for asset in current.get("assets", []):
        if asset.get("name") == ASSET:
            call("DELETE", f"{API}/repos/{args.repo}/releases/assets/{asset['id']}")
    with open(args.zip, "rb") as handle:
        data = handle.read()
    query = urllib.parse.urlencode({"name": ASSET})
    call("POST", f"{UPLOADS}/repos/{args.repo}/releases/{current['id']}/assets?{query}", data=data, content_type="application/zip")
    call("PATCH", f"{API}/repos/{args.repo}/releases/{current['id']}", {"name": "AuxSlappy", "body": body, "make_latest": "true"})
    print(f"uploaded {ASSET} ({size} bytes) to release {TAG} of {args.repo}")
    return 0


def feed(args):
    with open(args.file, encoding="utf-8") as handle:
        listing = json.load(handle)
    entries = [p for p in listing if p.get("InternalName") == "AuxSlappy"]
    if not entries:
        print(f"no AuxSlappy entry in {args.file}", file=sys.stderr)
        return 3
    changed = False
    for entry in entries:
        if entry.get("AssemblyVersion") != args.version:
            entry["AssemblyVersion"] = args.version
            entry["LastUpdate"] = str(int(time.time()))
            changed = True
    if not changed:
        print(f"feed already lists AuxSlappy {args.version}")
        return 0
    if args.dry_run:
        print(f"would set AuxSlappy to {args.version} in {args.file}")
        return 0
    with open(args.file, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(json.dumps(listing, indent=2, ensure_ascii=False) + "\n")
    print(f"feed now lists AuxSlappy {args.version}")
    return 10


def feed_version(args):
    with open(args.file, encoding="utf-8") as handle:
        listing = json.load(handle)
    for entry in listing:
        if entry.get("InternalName") == "AuxSlappy":
            print(entry.get("AssemblyVersion") or "")
            return 0
    return 3


def manifest(args):
    import zipfile
    with zipfile.ZipFile(args.zip) as archive:
        names = archive.namelist()
        if "AuxSlappy.dll" not in names or "AuxSlappy.json" not in names:
            print("the zip has no AuxSlappy.dll or AuxSlappy.json", file=sys.stderr)
            return 1
        data = json.loads(archive.read("AuxSlappy.json").decode("utf-8-sig"))
    if data.get("InternalName") != "AuxSlappy" or not data.get("AssemblyVersion"):
        print("the packaged manifest is not AuxSlappy's", file=sys.stderr)
        return 1
    print(data["AssemblyVersion"])
    return 0


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    r = commands.add_parser("release")
    r.add_argument("--repo", required=True)
    r.add_argument("--zip", required=True)
    r.add_argument("--version", required=True)
    r.add_argument("--upstream-version", required=True)
    r.add_argument("--commit", required=True)
    r.add_argument("--dry-run", action="store_true")
    r.set_defaults(run=release)
    f = commands.add_parser("feed")
    f.add_argument("--file", required=True)
    f.add_argument("--version", required=True)
    f.add_argument("--dry-run", action="store_true")
    f.set_defaults(run=feed)
    v = commands.add_parser("feed-version")
    v.add_argument("--file", required=True)
    v.set_defaults(run=feed_version)
    m = commands.add_parser("manifest")
    m.add_argument("--zip", required=True)
    m.set_defaults(run=manifest)
    args = parser.parse_args()
    try:
        return args.run(args)
    except ApiError as error:
        print(str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
