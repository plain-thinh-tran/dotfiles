#!/usr/bin/env python3
"""link-artifacts.py: point a PR description at the PR's artifacts.

Writes a TIP callout under the Fixes line, with one link per artifact on the PR. It only
touches the text between its two markers, and removes the callout when the PR has no artifacts.
Safe to rerun: an artifact keeps its earlier text unless you pass a new one.

Usage:
  link-artifacts.py <pr url> ["<artifact name>=<what it shows>" ...] [--dry-run]

Example:
  link-artifacts.py https://github.com/team-plain/services/pull/15008 \\
    "Before and now=what changes, and why it is safe"
"""

import json
import os
import re
import subprocess
import sys

START, END = "<!-- artifacts:start -->", "<!-- artifacts:end -->"
BLOCK = re.compile(re.escape(START) + r".*?" + re.escape(END) + r"\n*", re.S)
LINK = re.compile(r"\[(?:\\.|[^\]\\])*\]\([^)]*/artifacts/(\d+)\)(?: shows |: )(.+)")


def die(message):
    sys.exit(f"error: {message}")


def gh(*args, stdin=None):
    env = {k: v for k, v in os.environ.items() if k != "GH_TOKEN"}
    run = subprocess.run(["gh", *args], input=stdin, capture_output=True, text=True, env=env)
    if run.returncode != 0:
        die(f"gh {' '.join(args[:2])} failed: {run.stderr.strip()}")
    return run.stdout


def render(artifacts, shows, url):
    def link(a):
        name = re.sub(r"([\[\]\\])", r"\\\1", a["name"])
        return f"[{name}]({url}/artifacts/{a['number']})"

    if len(artifacts) == 1:
        text = shows.get(artifacts[0]["number"])
        lines = [f"> See it drawn: {link(artifacts[0])}" + (f" shows {text}." if text else "")]
    else:
        lines = ["> See it drawn:"]
        for a in artifacts:
            text = shows.get(a["number"])
            lines.append(f"> - {link(a)}" + (f": {text}" if text else ""))
    return "\n".join([START, "> [!TIP]", *lines, END])


def update(body, block):
    body = body.replace("\r\n", "\n")
    if body.count(START) != body.count(END) or body.count(START) > 1:
        die("the artifact markers in the description are broken; fix them by hand")
    if BLOCK.search(body):
        return BLOCK.sub(lambda _: block + "\n\n" if block else "", body, count=1)
    if not block:
        return body
    fixes = re.match(r"(?:>.*(?:\n|$))+", body)
    cut = fixes.end() if fixes else 0
    head, tail = body[:cut].rstrip("\n"), body[cut:].lstrip("\n")
    return "\n\n".join(part for part in (head, block, tail) if part)


def main():
    args = [a for a in sys.argv[1:] if a != "--dry-run"]
    if not args or args[0] in ("-h", "--help"):
        print(__doc__)
        return
    match = re.fullmatch(r"(https://github\.com/([^/]+/[^/]+)/pull/(\d+))/?", args[0])
    if not match:
        die(f"first argument must be a PR url, got: {args[0]}")
    url, repo, number = match.groups()

    if "gh-pr-artifact" not in gh("extension", "list"):
        die("missing extension: gh extension install github/gh-pr-artifact")
    # Without --commit all the list drops every artifact published before the latest push.
    listed = gh("pr-artifact", "list", number, "-R", repo, "--commit", "all", "--json", "number,name")
    artifacts = sorted({a["number"]: a for a in json.loads(listed or "[]")}.values(), key=lambda a: a["number"])

    body = json.loads(gh("api", f"repos/{repo}/pulls/{number}"))["body"] or ""
    old = BLOCK.search(body.replace("\r\n", "\n"))
    shows = {int(n): t.strip().rstrip(".") for n, t in LINK.findall(old.group(0))} if old else {}

    for arg in args[1:]:
        name, sep, text = arg.partition("=")
        hits = [a["number"] for a in artifacts if a["name"] == name]
        if not sep or not text.strip():
            die(f'expected "<artifact name>=<what it shows>", got: {arg}')
        if not hits:
            die(f"no artifact named {name!r} on the PR; it has: {', '.join(a['name'] for a in artifacts) or 'none'}")
        for n in hits:
            shows[n] = " ".join(text.split()).rstrip(".")

    for a in artifacts:
        if a["number"] not in shows:
            print(f"warning: {a['name']!r} has no text; pass \"{a['name']}=<what it shows>\"", file=sys.stderr)

    new = update(body, render(artifacts, shows, url) if artifacts else "")
    if "--dry-run" in sys.argv:
        print(new)
    elif new == body.replace("\r\n", "\n"):
        print("description already up to date")
    else:
        gh("api", "-X", "PATCH", f"repos/{repo}/pulls/{number}", "--input", "-", stdin=json.dumps({"body": new}))
        print(f"linked {len(artifacts)} artifact(s) in {url}")


if __name__ == "__main__":
    main()
