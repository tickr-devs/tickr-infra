"""Fails when a stack's rendered first-boot script is over EC2's user-data limit.

EC2 refuses user data over 16,384 bytes (the decoded bytes: plain text, or the gzip stream when
the stack passes base64gzip(...)). `terraform validate` never renders templatefile(), so only a
plan found the overflow of tickr-infra #5; this check renders the script the way main.tf does and
measures it in CI.

    python3 ops/aws/checks/user_data_size.py ops/aws/bot ops/aws/web

Rendering: ${files} becomes the runtime files' bundle as main.tf builds it (each file of
`runtime_files`, in that order, after a line "#==> NAME" and without its lines that are only a
comment, gzipped, base64), every other ${name}
a 64-character stand-in (longer than any real value: ids, versions, domains, sha256), and $${
the literal ${. Both gzips use Terraform's level (Go's default, 6 in Python's terms). The script
refuses a template directive (%{), which it does not render, and a runtime file that would
split the bundle wrongly: one with a line starting "#==> ", or one that is empty or does not end
with a newline (the next file's marker would join its last line)."""

import base64
import gzip
import re
import sys
from pathlib import Path

LIMIT_BYTES = 16384  # EC2 user-data limit (AWS protocol constant).
STAND_IN = "x" * 64  # Upper bound for one interpolated value; a sha256 is 64 characters.


LEVEL = 6  # Terraform's base64gzip: Go's default compression level, 6 in Python's terms.
COMMENT_LINE = re.compile(r"^[ \t]*#( .*)?\n", re.MULTILINE)  # Left out of the bundle (main.tf).
MARKER = "#==> "  # Line that starts each file in the bundle (main.tf, user-data.sh).


def bundle(stack: Path) -> str:
    main = (stack / "main.tf").read_text(encoding="utf-8")
    names = re.findall(r'"([^"]+)"', re.search(r"runtime_files = \[(.*?)\]", main, re.DOTALL)[1])
    parts = []
    for name in names:
        text = (stack / "files" / name).read_text(encoding="utf-8")
        if any(line.startswith(MARKER) for line in text.splitlines()):
            sys.exit(f"{stack}/files/{name}: a line starts with {MARKER!r}, which splits the bundle")
        if not text.endswith("\n"):
            sys.exit(f"{stack}/files/{name}: empty or no final newline, which joins the next file")
        parts.append(f"{MARKER}{name}\n{COMMENT_LINE.sub('', text)}")
    raw = "".join(parts).encode("utf-8")
    return base64.b64encode(gzip.compress(raw, compresslevel=LEVEL, mtime=0)).decode()


def render(stack: Path) -> bytes:
    text = (stack / "user-data.sh").read_text(encoding="utf-8")
    if "%{" in text:
        sys.exit(f"{stack}: template directives (%{{) are not rendered by this check")
    if "${files}" in text:
        text = text.replace("${files}", bundle(stack))
    text = re.sub(r"(?<!\$)\$\{[A-Za-z0-9_]+\}", STAND_IN, text)
    return text.replace("$${", "${").encode("utf-8")


def main() -> None:
    failed = False
    for arg in sys.argv[1:]:
        stack = Path(arg)
        rendered = render(stack)
        gzipped = "base64gzip(templatefile(" in (stack / "main.tf").read_text(encoding="utf-8")
        size = len(gzip.compress(rendered, compresslevel=LEVEL)) if gzipped else len(rendered)
        form = "gzip" if gzipped else "plain"
        print(f"{stack}: {size} of {LIMIT_BYTES} bytes ({form}; {len(rendered)} plain)")
        if size > LIMIT_BYTES:
            print(f"{stack}: over EC2's user-data limit", file=sys.stderr)
            failed = True
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
