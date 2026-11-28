# Intent

Intent is the client for the full prompt-injection detector, `cordon-mini`, served by the
[Inola API](https://inola.ai/docs/) (AI Cordon is now Inola; the package name is unchanged). It has the same Python API
and CLI as [Picket](https://github.com/AICordon/aicordon/blob/main/docs/picket.md). It needs an API key
and network access.

Intent finds instructions addressed to the model in any wording, including ones hidden in markup.
Default operating point: FPR 1e-4, about one false alarm per 10 000 clean documents.

The text you check is sent to the Inola API. If it must not leave your machine, use Picket.

## API key

The client looks for the key in this order:

1. `intent.load(api_key="aig_...")`
2. the `INOLA_API_KEY` environment variable (the former `AICORDON_API_KEY` is still read)
3. `~/.config/aicordon/credentials`, written by `aicordon login` (mode 0600)

```console
$ aicordon login                   # prompts for the key, verifies it with the API, saves it
$ echo "$KEY" | aicordon login     # non-interactive
$ aicordon login --status          # the key in use (masked) and where it came from
$ aicordon logout                  # deletes the saved key
```

Get a key at [inola.ai](https://inola.ai). Keys issued by the former AI Cordon API do not work.

The client calls `POST /v1/infer` with model `cordon-mini`. The address defaults to
`https://api.inola.ai`; override it with `base_url=` or `INOLA_API_URL` (or the former
`AICORDON_BASE_URL`). Another model is chosen with `detector=`; the former name `intent` means
`cordon-mini`.

## Python

```python
from aicordon import intent

det = intent.load()

rep = det.check(text)                 # Report; a flagged text is one finding over the whole text
reps = det.check_all(texts)           # many texts, 4 requests in parallel, order preserved

a = det.assess(text)                  # full API answer
a.flagged, a.score, a.version         # version: "cordon-mini-2.2.1"

det = intent.load(fpr="1e-3")         # the service's verdict at FPR 1e-2, 1e-3 or 1e-4
```

Intent works in mode `ipi` (text your code fetched: documents, pages, tool results), which is the
default: `mode` does not need to be passed. `mode="dpi"` (text a user typed) raises
`intent.UnsupportedMode`; use Picket for it.

The guards take Intent the same way:

```python
from aicordon.guard import InjectionGuard

guard = InjectionGuard(detector="intent")      # default: "picket"
```

`TurnGuard(detector="intent")` and `DialogueGuard(detector="intent")` with a `dpi` role raise
`UnsupportedMode`.

Use `check` in applications. Use `assess` for benchmarks: it returns a score for every document,
including those without findings.

## Behaviour

* **The verdict is per document.** The API returns a score and a verdict, not the position of the
  injection: a flagged text is one finding spanning the whole text, and `a.spans` is empty. Picket
  points at the matched phrase if you need a position.
* **Texts the API will not take are not judged.** A text that is too long (413) or refused (400)
  gets no findings; `assess` returns `judged=False` with the reason.
* **Findings have no technique name.** Every finding is `IPI/Intent`. Picket names the technique if
  you need it.
* **Errors raise.** Network errors, a rejected key and an unpaid account raise `EngineUnavailable`.
  429 and 5xx responses are retried with backoff and `Retry-After`.
