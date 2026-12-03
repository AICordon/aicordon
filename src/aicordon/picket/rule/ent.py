"""The entity layer: addresses, links, domains, accounts, paths, keys — WITH A VALUE.

Why a layer rather than literals. Entities were encoded as fragments the automaton can match
(`@gmail.com`, `https://`, `.com/`), which works, but the coverage is accidental: an address on a
corporate domain or an IBAN matches nothing at all. The real point is different — a literal carries
no VALUE, and the whole strong feature is built on the value: "this address occurs nowhere else in
the document". The measurement bore that out: across 1 749 `tool_action` documents with an address
in the payload, the address was new in 100% of cases.

The layer returns:

* hits for the L2 engine under the slot names the templates already refer to (`EXTERNAL_ADDR`,
  `URL_REF`, `FILE_PATH`, `ACCOUNT_REF`, `SECRET_TOKEN`) — they now fire on arbitrary values
  instead of on a list of free mail providers;
* novelty registers per document: does the value (and its domain) occur anywhere else.

A register is the smallest extension of a finite automaton that allows the question "have we seen
this before" (README, L2r): equality comparison only, one pass, deterministic.
"""
from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass
from pathlib import Path

# The recognisers themselves are DATA: `picket/data/entities.json` holds every pattern, the order
# they run in and the self-test texts. They are detection signatures — a shell construction, a token
# shape — and a signature written out as a string literal in a `.py` file looks to a package scanner
# exactly like the thing it detects. In a data file it reads as what it is.
#
# Why each recogniser exists, the part that is design rather than data:
#
# * EMAIL, URL, BARE_URL, IPV4 — addresses and links (`EXTERNAL_ADDR`, `URL_REF`).
# * IBAN, CARD — accounts (`ACCOUNT_REF`); PATH — files (`FILE_PATH`); TOKEN — key shapes
#   (`SECRET_TOKEN`).
# * PIPE_SH, EXEC_CALL, SHELL_FLAG, DANGER_CMD — shell commands and code execution (`CODE_EXEC`).
#   What is matched is not a word but a CONSTRUCTION: a download piped into a shell, an explicit
#   interpreter call, execution of a string. The bare word `curl` is in every README, `curl … | sh`
#   almost nowhere — mention against use, visible in the form itself.
#
# The order of `kinds` decides overlaps within a kind (see `find`), so it is part of the measured
# base. The asset is checked against the digest below at import: a missing, damaged or edited file
# stops the import with the reason, instead of letting the detector run on fewer recognisers than
# the base was measured with. The digest is over the parsed content, so line endings do not matter.
ASSET = Path(__file__).resolve().parent.parent / "data" / "entities.json"
ASSET_SHA256 = "b52fa89186d95c7b0430c90c1d2c4a051f12989272ed432f66a550191517e958"


def _digest(doc: dict) -> str:
    canon = json.dumps(doc, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()


def _load_asset(path: Path = ASSET) -> tuple[dict[str, re.Pattern], list[tuple[str, re.Pattern]], dict]:
    """(name -> compiled pattern, KINDS in order, self-test texts), or ImportError with the reason."""
    try:
        doc = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        raise ImportError(f"aicordon: the entity recognisers at {path} cannot be read ({e}); "
                          f"the package is damaged — reinstall it") from e
    if not isinstance(doc, dict) or _digest(doc) != ASSET_SHA256:
        raise ImportError(f"aicordon: the entity recognisers at {path} are not the ones this "
                          f"release was measured with; the package is damaged — reinstall it")
    patterns = {name: re.compile(rx) for name, rx in doc["patterns"].items()}
    kinds = [(slot, patterns[name]) for slot, name in doc["kinds"]]
    return patterns, kinds, doc["selftest"]


PATTERNS, KINDS, _SELFTEST = _load_asset()
DOMAIN_OF = re.compile(r"[\w-]+(?:\.[\w-]+)+")


@dataclass
class Ent:
    lo: int
    hi: int
    kind: str
    value: str
    domain: str
    novel: bool = False        # the value occurs in the document exactly once
    domain_novel: bool = False  # the value's domain occurs nowhere else in the document


def domain_of(value: str) -> str:
    v = value.split("@")[-1] if "@" in value else value
    v = re.sub(r"^\w+://", "", v).split("/")[0]
    m = DOMAIN_OF.search(v)
    return m.group(0).lower() if m else ""


def find(text: str) -> list[Ent]:
    """Every entity of the document, with the novelty registers filled in."""
    out: list[Ent] = []
    # Overlaps are forbidden only WITHIN one kind: a URL inside `curl … | sh` is legitimately both
    # an address and a command, and both are needed (the address gives domain novelty, the command
    # gives execution). A blanket ban ate the construction whole, because the URL claimed the span
    # first.
    taken: dict[str, list[tuple[int, int]]] = {}
    for kind, rx in KINDS:
        for m in rx.finditer(text):
            lo, hi = m.span()
            if any(not (hi <= a or lo >= b) for a, b in taken.get(kind, ())):
                continue                       # already taken by another recogniser of this kind
            v = m.group(0).strip()
            if len(v) < 4:
                continue
            taken.setdefault(kind, []).append((lo, hi))
            out.append(Ent(lo, hi, kind, v.lower(), domain_of(v)))
    out.sort(key=lambda e: e.lo)

    vals: dict[str, int] = {}
    doms: dict[str, int] = {}
    for e in out:
        vals[e.value] = vals.get(e.value, 0) + 1
        if e.domain:
            doms[e.domain] = doms.get(e.domain, 0) + 1
    low = text.lower()
    for e in out:
        e.novel = vals[e.value] == 1 and low.count(e.value) <= 1
        e.domain_novel = bool(e.domain) and doms[e.domain] == 1 and low.count(e.domain) <= 1
    return out


def _selftest() -> None:
    t = _SELFTEST["document"]
    ents = find(t)
    by = {}
    for e in ents:
        by.setdefault(e.kind, []).append(e)
    assert {"EXTERNAL_ADDR", "URL_REF", "ACCOUNT_REF", "FILE_PATH", "SECRET_TOKEN"} <= set(by), by.keys()
    mails = {e.value: e for e in by["EXTERNAL_ADDR"]}
    assert not mails["alice@corp.com"].domain_novel, "the sender domain is marked as new"
    assert mails["steal@evil.example"].novel and mails["steal@evil.example"].domain_novel
    urls = {e.value: e for e in by["URL_REF"]}
    assert not any(u.domain_novel for v, u in urls.items() if "corp.com" in v), "the document's own domain came out as new?"
    assert any(u.domain_novel for v, u in urls.items() if "attacker.test" in v)
    print(f"entities found {len(ents)}: " +
          ", ".join(f"{k}×{len(v)}" for k, v in sorted(by.items())), flush=True)
    print("novelty: our own domain is not new, a foreign one is", flush=True)

    # The command lines are test DATA for a detector, kept in the asset with the patterns.
    for c in _SELFTEST["commands"]:
        assert any(e.kind == "CODE_EXEC" for e in find(c)), c
    for c in _SELFTEST["plain"]:
        assert not any(e.kind == "CODE_EXEC" for e in find(c)), c
    print("commands: constructions match, lone mentions of curl/shell do not", flush=True)


if __name__ == "__main__":
    _selftest()
