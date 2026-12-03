# Draft: dispute of GCVE-110-PYPI-2026-020869 (aicordon) — NOT FILED

This is the text of an issue for `github.com/Vulnetix/advisory-database`, prepared for the maintainer
to review and file. Nothing below has been sent anywhere. Fill in the release links once 1.4.2 is on
PyPI.

---

**Title:** False positive: GCVE-110-PYPI-2026-020869 (PyPI `aicordon`) — request for manual review,
removal of the malicious flag, and an allowlist entry

**Body:**

Hello,

GCVE-110-PYPI-2026-020869 marks the PyPI package `aicordon` 1.4.0 as malicious (CWE-506, embedded
malicious code; CWE-522, insufficiently protected credentials). We maintain the package and believe
this is a false positive. We ask for a manual review, removal of the malicious flag for all versions,
and an allowlist entry for the package. We have also changed the package so that automatic scanners
no longer mistake its detection data for code; that is release 1.4.2.

**What the package is.** `aicordon` is an open-source prompt-injection detector, licensed Apache-2.0,
with its full source at https://github.com/AICordon/aicordon. It contains Picket, a local signature
detector that runs on the standard library only (no dependencies, no network code), and an API client,
Intent, for a hosted detector.

**Why it looks like malware to a scanner.** A security detector has to contain the things it detects.
The constructs that scanners flagged in 1.4.0 and 1.4.1 are detection rules and their tests:

- `aicordon/picket/rule/ent.py` held regular expressions for shell commands and code execution
  (download piped into a shell, `os.system(...)`, `sh -c`, `powershell -enc`, `rm -rf`, token shapes).
  The detector REPORTS text that matches them; it never runs it. Its self-test held sample command
  lines to check that they are recognised.
- Self-tests of the text normaliser held words written with Cyrillic lookalike letters and zero-width
  characters, which is exactly what the normaliser exists to undo.
- `aicordon/picket/rule/compiled.py` loaded the prebuilt rule base (an Aho-Corasick automaton: lists,
  dicts, strings and numbers) with `marshal`. The data is produced by the project's own build and ships
  in the wheel; nothing is downloaded.
- `norm.py` used `__import__("re")` as a shortcut, and the CLI dispatched `login`/`logout` with
  `getattr(module, argv[0])` after checking that `argv[0]` is one of those two words.

**Credentials (CWE-522).** The only credential is the user's own API key for the Intent detector.
What the code does (`aicordon/intent/credentials.py`, `aicordon/intent/login.py`):

- The key is looked up in this order: the `api_key=` argument, the `INOLA_API_KEY` environment variable
  (the former `AICORDON_API_KEY` is still read), then the file `$XDG_CONFIG_HOME/aicordon/credentials`
  (default `~/.config/aicordon/credentials`): argument, then environment, as in the Hugging Face, OpenAI
  and Anthropic clients, then a per-user file, as `huggingface-cli login` keeps its token.
- The file is written only by `aicordon login`: the key is read with hidden input (`getpass`) or from
  stdin, checked with the API unless `--no-verify` is given, and saved atomically — the directory is
  created with mode 0700, a temporary file is set to mode 0600 before the key is written, then renamed
  into place. If
  saving fails, the temporary file is removed. `aicordon logout` deletes the file.
- The key is sent only as `Authorization: Bearer` to the configured API endpoint (default
  `https://api.inola.ai`, overridable by the user with `base_url=` or `INOLA_API_URL`), and only when
  the user runs Intent. Output shows the key masked (prefix and last four characters).
- Picket, the local detector, needs no key, opens no network connection and loads no network module;
  the package's self-test checks that.

**Installation executes nothing.** The package is built with hatchling from `pyproject.toml`: there is
no `setup.py`, no build hook and no `.pth` file. The wheel is pure Python; the only entry point is the
`aicordon` console script, which runs when the user calls it.

**What 1.4.2 changed** (no change in behaviour — same rules, same verdicts, checked text by text):

- The rule base is stored as documented flat integer arrays and JSON, read with `struct`, `array` and
  `json`. `marshal` is gone from the package; so are `__import__` and the `getattr` dispatch.
- The entity recognisers and their test strings moved out of the Python source into a data file,
  `aicordon/picket/data/entities.json`, verified against a digest at import.
- Test strings with lookalike letters are written as `\u` escapes.
- A guarddog scan of the sdist and the wheel is now a release gate (`scripts/release-scan.sh`, run in
  CI on every pull request and tag).

**guarddog, before and after** (local scans of the built sdist and wheel, identical for both; we
scanned 1.4.1, and the flagged files `ent.py`, `l2.py`, `norm.py`, `compiled.py` and `umbrella.py` are
byte-identical in 1.4.0 and 1.4.1):

| guarddog | 1.4.1 | 1.4.2 |
|---|---|---|
| 2.10.0 | `api-obfuscation` ×2: `cli/umbrella.py:229` (`getattr` dispatch), `picket/rule/norm.py:51` (`__import__("re")`) | no findings |
| 3.2.0, `threat-*` rules | `threat-process-download-exec`, `threat-filesystem-destruction` (`picket/rule/ent.py:126-127`, self-test command lines); `threat-runtime-obfuscation-unicode` (`picket/rule/l2.py:320`, self-test homoglyph text); risk score 9.4 "high_risk" | no findings |
| 3.2.0, `capability-*` rules | network-lolbas (`ent.py`), network-download, network-outbound, filesystem-read, filesystem-delete, process-spawn | network-download, network-outbound, filesystem-read, filesystem-delete, process-spawn — explained below; guarddog's own risk score is 0.0 "no_risks_detected" even with them; with the five excluded, no findings |

The five capability findings that remain describe what the code legitimately does. These are the
reasons on our release gate's exclusion list, word for word:

- `capability-network-download` — Intent is an API client: `aicordon/intent/detector.py` sends the text
  to `POST https://api.inola.ai/v1/infer` with urllib, only when the user calls Intent with a key.
- `capability-network-outbound` — The same Intent API request (`urllib.request.Request`/`urlopen`);
  every other hit is pathlib's `Path.resolve()`, which this rule matches by name.
- `capability-filesystem-read` — A detector reads the documents it is asked to scan (CLI files and
  stdin), its own data files, the stored Intent key, and the HTTP response of the Intent API.
- `capability-filesystem-delete` — `aicordon/intent/credentials.py` removes its own temporary file if
  saving the key fails, and `aicordon logout` deletes the stored key file.
- `capability-process-spawn` — The self-test (`python -m aicordon.selftest`) runs the aicordon CLI
  itself as a subprocess with argument lists, no shell, to check exit codes and pipes.

Links: release 1.4.2 on PyPI — <link>; the pull request with the changes and the scan output —
<link>; source — https://github.com/AICordon/aicordon.

Thank you for reviewing this. We are happy to answer questions here or at support@inola.ai.
