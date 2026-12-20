"""Publish per-commit builds and maintain a rolling download without touching stable releases."""
from datetime import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys

PLAN = Path("build/plan")
OUTPUT = Path("build/releases")
KEEP = 100
MARK = "<!-- pe:automated-build -->"
EDGE = "latest-build"
REPO = "repos/{owner}/{repo}"


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def api(route, *args):
    return json.loads(run("gh", "api", f"{REPO}/{route}", *args))


def build_version(created_at, number):
    # GitHub records created_at in UTC. A rerun keeps the original date and number.
    created = datetime.strptime(created_at, "%Y-%m-%dT%H:%M:%SZ")
    return f"{created:%Y.%m}.{int(number)}"


def plan():
    ref = os.environ["GITHUB_REF"]
    head = run("git", "rev-parse", "HEAD")
    if ref == "refs/heads/main":
        # Repair holes from interrupted pushes, including orphaned tags. Newest
        # first so an old revision cannot block the current download.
        published = releases()
        commits = run("git", "rev-list", "--topo-order", f"--max-count={KEEP}", head).splitlines()
        entries = [(sha, "build-" + sha) for sha in commits
                   if "build-" + sha not in published and
                   run("git", "ls-tree", "--name-only", sha, ".github/workflows/release.yml")]
    else:
        if not re.fullmatch(r"refs/tags/v[0-9]+\.[0-9]+\.[0-9]+", ref):
            raise SystemExit("Expected a vX.Y.Z stable tag")
        run("git", "merge-base", "--is-ancestor", head, "origin/main")
        entries = [(head, ref.split("/")[-1])]
    PLAN.parent.mkdir(exist_ok=True)
    PLAN.write_text("".join(f"{sha} {tag}\n" for sha, tag in entries))
    workflow = api("actions/runs/" + os.environ["GITHUB_RUN_ID"])
    version = build_version(workflow["created_at"], os.environ["GITHUB_RUN_NUMBER"])
    with open(os.environ["GITHUB_ENV"], "a") as env:
        print("PE_VERSION=" + version, file=env)
        print("BUILD_PE=" + ("yes" if entries else "no"), file=env)


def managed(release):
    return (release["prerelease"] and not release["draft"]
            and (release.get("body") or "").startswith(MARK)
            and re.fullmatch(r"build-[0-9a-f]{40}", release["tag_name"]) is not None)


def history(releases, newest_first):
    owned = {r["tag_name"][6:]: r for r in releases if managed(r)}
    return [owned[sha] for sha in newest_first if sha in owned]


def releases():
    pages = api("releases?per_page=100", "--paginate", "--slurp")
    return {r["tag_name"]: r for page in pages for r in page}


def mirror(newest, existing):
    tag = newest["tag_name"]
    sha = tag[6:]
    notes = f"{MARK}\nLatest build from {sha}. [Commit release]({newest['html_url']})"
    if existing:
        if not existing["prerelease"] or existing["draft"] or not (existing["body"] or "").startswith(MARK):
            raise SystemExit("Refusing to replace an unmanaged release")
        if existing["body"] == notes and any(a["name"] == "PE.dmg" for a in existing["assets"]):
            return
    # Use the published bytes even on retries, so the alias always matches its attestation.
    folder = OUTPUT / EDGE
    run("gh", "release", "download", tag, "-p", "PE.dmg", "-D", str(folder), "--clobber")
    asset = str(folder / "PE.dmg")
    if existing:
        run("gh", "release", "upload", EDGE, asset, "--clobber")
        api("git/refs/tags/" + EDGE, "-X", "PATCH", "-f", "sha=" + sha, "-F", "force=true")
        run("gh", "release", "edit", EDGE, "--notes", notes)
    else:
        run("gh", "release", "create", EDGE, asset, "--target", sha, "--prerelease",
            "--latest=false", "--title", "Latest development build", "--notes", notes)


def publish():
    existing = releases()
    for entry in PLAN.read_text().splitlines():
        sha, tag = entry.split()
        stable = tag.startswith("v")
        if tag in existing:
            r = existing[tag]
            if (not stable and not managed(r)) or r["draft"] or not any(
                    a["name"] == "PE.dmg" for a in r["assets"]):
                raise SystemExit(f"Check existing release {tag} before retrying")
            continue
        if not stable:
            if not run("git", "tag", "--list", tag):
                api("git/refs", "-f", "ref=refs/tags/" + tag, "-f", "sha=" + sha)
            if api("git/ref/tags/" + tag)["object"]["sha"] != sha:
                raise SystemExit(f"Unexpected target for {tag}")
        title = "PE " + os.environ["PE_VERSION"]
        flags = (["--verify-tag", "--generate-notes", "--title", f"{title} ({tag})"] if stable else
                 ["--verify-tag", "--prerelease", "--latest=false",
                  "--title", title, "--notes", f"{MARK}\nBuilt from {sha}."])
        print(run("gh", "release", "create", tag, str(OUTPUT / tag / "PE.dmg"), *flags))
    if os.environ["GITHUB_REF"] != "refs/heads/main":
        return
    current = releases()
    ordered = history(current.values(), run("git", "rev-list", "--topo-order", "origin/main").splitlines())
    if not ordered:
        return
    mirror(ordered[0], current.get(EDGE))
    for candidate in ordered[KEEP:]:
        # Recheck ownership and target immediately before removing a generated tag.
        tag = candidate["tag_name"]
        fresh = api("releases/tags/" + tag)
        if (managed(fresh) and fresh["id"] == candidate["id"]
                and api("git/ref/tags/" + tag)["object"]["sha"] == tag[6:]):
            run("gh", "release", "delete", tag, "--cleanup-tag", "--yes")


if __name__ == "__main__":
    {"plan": plan, "publish": publish}[sys.argv[1]]()
