from .support import Finding

HISTORY = []

FORBIDDEN_PATHS = (
    "CLAUDE.md",
    "CONTEXT.md",
    "PRODUCT.md",
    ".claude/skills",
    ".cursor/agents",
)


def check(repository):
    findings = []
    for rel in FORBIDDEN_PATHS:
        path = repository.root / rel
        if path.exists():
            findings.append(
                Finding(
                    rel,
                    1,
                    "Do not re-introduce pruned duplicate/obsolete agent prose. Encode enforceable rules in scripts/agent_rules/ instead.",
                )
            )
    return findings


def readd_duplicate_rules(root):
    (root / "CLAUDE.md").write_text("# Duplicate rules\n")


RECONSTRUCTIONS = [
    ("re-introducing pruned CLAUDE.md duplicate prose", readd_duplicate_rules),
]
