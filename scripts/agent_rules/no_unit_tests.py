import re

from .support import Finding

HISTORY = []

SWIFT_TEST_RE = re.compile(r"^\s*(?:import\s+(?:XCTest|Testing)\b|@Test\b)", re.MULTILINE)
TS_UNIT_TEST_NAME_RE = re.compile(r"(?:_test|\.test)\.ts$")


def check(repository):
    findings = []
    for file, source in repository.sources.items():
        if file.startswith("CreatorContentOS/") and file.endswith(".swift"):
            match = SWIFT_TEST_RE.search(source)
            if match:
                line = source.count("\n", 0, match.start()) + 1
                findings.append(
                    Finding(
                        file,
                        line,
                        "Do not add Swift unit tests (XCTest/Testing). Use TesterArmy E2E scenarios instead.",
                    )
                )
        elif file.endswith(".ts") and TS_UNIT_TEST_NAME_RE.search(file):
            findings.append(
                Finding(
                    file,
                    1,
                    "Do not add TypeScript unit test files (*_test.ts / *.test.ts). Use TesterArmy E2E scenarios instead.",
                )
            )
    gen_dir = repository.root / "supabase/functions/mira-generation"
    if gen_dir.is_dir():
        for path in sorted(gen_dir.rglob("*.ts")):
            rel = str(path.relative_to(repository.root))
            if TS_UNIT_TEST_NAME_RE.search(rel):
                findings.append(
                    Finding(
                        rel,
                        1,
                        "Do not add backend unit test files. Use e2e.mira-api.config.ts scenarios instead.",
                    )
                )
    return findings


def add_swift_unit_test(root):
    target = root / "CreatorContentOS/Mira/Core/MiraUnitTestViolation.swift"
    target.write_text("import XCTest\nfinal class MiraUnitTestViolation: XCTestCase {}\n")


def add_ts_unit_test(root):
    target = root / "supabase/functions/mira-generation/contracts_test.ts"
    target.write_text("Deno.test('forbidden', () => {});\n")


RECONSTRUCTIONS = [
    ("adding a Swift XCTest file under CreatorContentOS", add_swift_unit_test),
    ("adding a Deno unit test under mira-generation", add_ts_unit_test),
]
