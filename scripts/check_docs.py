"""Check inline local Markdown links in the Git index, without using local-only files."""

import posixpath
import re
import subprocess
import sys
from functools import lru_cache
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
LINK = re.compile(r"\]\(([^()\s]+)(?:\s+\"[^\"]*\")?\)")
HEADING = re.compile(r"^#{1,6}\s+(.+?)\s*$")


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT).decode("utf-8")


@lru_cache(maxsize=None)
def lines(path):
    """Skip fenced examples. Line numbers refer to the staged Markdown."""
    result = []
    fence = None
    for n, line in enumerate(git("show", ":" + path).splitlines(), 1):
        marker = re.match(r"^\s*(`{3,}|~{3,})", line)
        if marker and not fence:
            fence = marker[1]
        elif fence and re.fullmatch(rf"\s*{fence[0]}{{{len(fence)},}}\s*", line):
            fence = None
        elif not fence:
            result.append((n, line))
    return result


@lru_cache(maxsize=None)
def anchors(path):
    result = set()
    for _, line in lines(path):
        heading = HEADING.match(line)
        if heading:
            title = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading[1])
            slug = re.sub(r"[^\w -]", "", title.lower()).replace(" ", "-")
            anchor, suffix = slug, 0
            while anchor in result:
                suffix += 1
                anchor = f"{slug}-{suffix}"
            result.add(anchor)
        result.update(re.findall(r'<a (?:id|name)="([^"]+)"', line))
    return result


def main():
    files = set(git("ls-files", "-z").split("\0")) - {""}
    docs = sorted(
        p for p in files
        if p.endswith(".md") and (p.startswith("docs/") or p in {"README.md", "README_EN.md"})
    )
    dirs = {parent.as_posix() for p in files for parent in Path(p).parents}
    links = {path: set() for path in docs}
    total = errors = 0
    for path in docs:
        for n, line in lines(path):
            for match in LINK.finditer(re.sub(r"`+[^`]+`+", "", line)):
                url = urlsplit(match[1])
                if url.scheme or url.netloc:
                    continue
                total += 1
                target = unquote(url.path)
                if target:
                    target = posixpath.normpath(
                        posixpath.join(posixpath.dirname(path), target)
                    ).lstrip("/")
                else:
                    target = path
                if target in links:
                    links[path].add(target)
                fragment = unquote(url.fragment)
                if target not in files and target not in dirs:
                    issue = "missing target"
                elif (
                    fragment and target.endswith(".md") and target in files
                    and fragment not in anchors(target)
                ):
                    issue = "missing heading"
                else:
                    continue
                errors += 1
                print(f"{path}:{n}: {issue}: {match[1]}")
    seen = set()
    queue = ["docs/README.md"]
    while queue:
        path = queue.pop()
        if path not in seen:
            seen.add(path)
            queue.extend(links.get(path, ()))
    for path in docs:
        if path.startswith("docs/") and path not in seen:
            print(f"{path}: not reachable from docs/README.md")
            errors += 1
    print(f"{len(docs)} documents, {total} local links, {errors} errors")
    return int(errors > 0)


if __name__ == "__main__":
    sys.exit(main())
