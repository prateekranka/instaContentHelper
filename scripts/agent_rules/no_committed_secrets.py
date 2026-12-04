import re

from .support import Finding

HISTORY = []

SECRET_PATTERNS = [
    ("OpenAI/Stripe-style secret key", re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b")),
    ("Supabase secret key", re.compile(r"\bsb_secret_[A-Za-z0-9_-]{12,}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{30,}\b")),
    ("Hardcoded JWT token", re.compile(r"\beyJhbGciOi[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]{12,}\.[A-Za-z0-9_-]{12,}\b")),
]


def scan_text(file, source):
    findings = []
    for label, pattern in SECRET_PATTERNS:
        for match in pattern.finditer(source):
            line = source.count("\n", 0, match.start()) + 1
            findings.append(
                Finding(
                    file,
                    line,
                    f"Do not hardcode credentials ({label}). Load runtime secrets via gitignored LocalRuntime.xcconfig or environment variables.",
                )
            )
    return findings


def check(repository):
    findings = []
    for file, source in repository.sources.items():
        findings.extend(scan_text(file, source))
    gen_dir = repository.root / "supabase/functions/mira-generation"
    if gen_dir.is_dir():
        for path in sorted(gen_dir.rglob("*.ts")):
            rel = str(path.relative_to(repository.root))
            findings.extend(scan_text(rel, path.read_text()))
    return findings


def inject_api_key(root):
    target = root / "CreatorContentOS/Mira/Core/MiraStore.swift"
    with target.open("a") as fh:
        fh.write('\nprivate let leakedKey = "AIzaSyDummyKeyValueForLinterProof1234567890"\n')


RECONSTRUCTIONS = [
    ("hardcoding a Google API key in Swift source", inject_api_key),
]
