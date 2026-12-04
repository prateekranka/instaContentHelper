import re

from .support import Finding

HISTORY = []

DISALLOWED_COLOR_RE = re.compile(
    r"(?:Color)?\.(blue|purple|pink|orange|indigo|teal|cyan|mint|brown)\b"
)


def occurrences(file, source):
    if not file.startswith("CreatorContentOS/Mira/Views/") or not file.endswith(".swift"):
        return
    for match in DISALLOWED_COLOR_RE.finditer(source):
        line = source.count("\n", 0, match.start()) + 1
        yield (file, match.group(1)), line


def check(repository):
    return repository.added(
        occurrences,
        "Mira UI is monochrome (black, white, neutral gray); use MiraTheme tokens instead of chromatic brand colors.",
    )


def add_chromatic_color(root):
    target = root / "CreatorContentOS/Mira/Views/MiraRootView.swift"
    with target.open("a") as fh:
        fh.write("\nprivate let badAccent = Color.purple\n")


RECONSTRUCTIONS = [
    ("adding a chromatic Color.purple token in a Mira view", add_chromatic_color),
]
