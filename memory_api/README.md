# Local Memory (minimemory) for Cortex AI Agent

Cortex now optionally enriches every prompt with an offline associative
memory layer powered by **minimemory 0.10.0**.

Architecture:

```
Chat / Loop Screen prompt
        |
        v
Cortex AI Agent (Flutter)
  MemoryService  --HTTP localhost-->  memory_api/server.py  (this folder)
                                             |
                                             v
                                   minimemory FederatedBrain
                                   frame.db (router) + science.db,
                                   nature.db, environment.db, ...
```

The Flutter app is NEVER a hard dependency on memory: when the service is
off, slow, or missing, Cortex continues exactly as before.

## 1. Install (Termux, same phone as Cortex)

```bash
# copy the minimemory folder and this memory_api folder to the phone, then:
pkg install python
cd ~/minimemory
python -m pip install --no-build-isolation .
# (or: pip install dist/minimemory-0.10.0-py3-none-any.whl)

cd ~/memory_api
python server.py --root ~/minimemory_data --port 8765
```

You should see: `cortex-memory-api on http://127.0.0.1:8765`.

## 2. Enable in the app

Settings -> Local Memory (minimemory):
1. Turn on "Enrich prompts with local memory"
2. Endpoint stays `http://127.0.0.1:8765` (Termux runs on the same device)
3. Tap "Test connection" -> should report `Memory OK - N memories`

Cleartext HTTP is allowed ONLY for 127.0.0.1/localhost via the app's
network security config; all other hosts still require HTTPS.

## 3. Using it

* Every chat prompt / loop run first asks memory for relevant context.
  If any exists, the LLM receives:
  `MEMORY CONTEXT:\n[DOMAIN]\n- fact (source=..., confidence=...)\n\nUSER REQUEST:\n<your text>`
* The memory step is visible in the Loop Engine's Init step detail
  ("memory: context attached" / "no context" / "unavailable").
* Explicit learn: long-press any chat message -> "Saved to local memory".
* Storage is append-only and provenance-tracked (source, confidence,
  timestamps). Similarity is evidence, not truth.

## 4. API endpoints

| Method | Path              | Body                                   |
|--------|-------------------|----------------------------------------|
| GET    | /health           | -                                      |
| POST   | /memory/recall    | {query, top_k?, max_domains?}          |
| POST   | /memory/search    | {query, domain?, top_k?}               |
| POST   | /memory/remember  | {content} or {question, answer}        |
| POST   | /memory/bundle    | {query, max_context_chars?}           |

Run tests (requires pytest):

```bash
python -m pytest memory_api -q        # 13 passed
```
