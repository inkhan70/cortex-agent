# minimemory 0.10.0 — Associative Local Memory

`minimemory` is an offline-first SQLite memory layer for local AI applications. Version 0.7 adds an **associative memory layer** designed for multimodal applications, structured knowledge, programming knowledge, code components, entity relationships, and grounded retrieval.

## What it does

- Persistent Q&A memory (`MemoryQA`).
- Semantic/fallback text search.
- Episodic and semantic memories.
- Entity and relationship graph.
- Associative recall: lexical similarity + optional embeddings + graph links + confidence.
- Multimodal-ready storage: images/audio can be represented by captions/concepts plus application-provided embeddings.
- Programming dictionary with compact English meanings.
- Code-component storage with dependency/provenance/license metadata.
- Project planning helper that identifies missing requirements before code generation.
- Bounded text refinement and verification hooks.
- SQLite WAL, integrity checks, backups and no mandatory third-party dependencies.

## Important design rule

Similarity is evidence, not truth. Association is not proof. Every retrieved memory can carry source, confidence, timestamps and metadata. The library does not claim to reproduce a human brain; it implements useful computational patterns such as associative retrieval and persistent episodic/semantic storage.

## Quick start

```python
from minimemory import LocalBrain

with LocalBrain("memory.db") as brain:
    brain.seed_programming_knowledge()
    brain.remember(
        "A previous trip included a snowy mountain, pine forest and lake.",
        memory_type="episodic",
        source="user",
        confidence=0.9,
        metadata={"trip": "example"},
    )
    print(brain.recall("mountain lake"))
```

## Image/multimodal memory

The core does not force a particular vision model. Your Android/local AI application can calculate an image embedding and pass it to `remember_image`:

```python
brain.remember_image(
    "snowy mountain, pine forest, lake",
    embedding=image_vector,
    metadata={"asset_id": "photo-17", "location": "unknown"},
)
```

The binary image stays in your application's file storage. SQLite stores concepts, provenance and the optional vector. This keeps the core lightweight for Termux.

## Associative recall

A query can activate multiple memory paths:

```text
query
  ├─ lexical similarity
  ├─ optional embedding similarity
  ├─ entity matches
  ├─ graph relationships
  └─ confidence/importance
             ↓
        memory bundle
             ↓
          local LLM
```

A strong match should not be treated as proof of identity. If several entities share a name, keep them separate and require context for disambiguation.

## Programming knowledge

```python
from minimemory import LocalBrain

with LocalBrain("coding.db") as brain:
    count = brain.seed_programming_knowledge()
    print(count)
    print(brain.associative.search_programming("Python function"))
```

The seed contains concise original definitions for languages, concepts, keywords, web terms, databases, testing, and software-engineering concepts. Extend it with `add_programming_term` and preserve source/license information for imported material.

## Code components

Store reusable, user-owned or properly licensed components with language, platform, dependencies, tests, version and provenance. This lets a local LLM retrieve small verified building blocks instead of blindly copying large code corpora.

## Project planning

```python
from minimemory import ProjectPlanner

plan = ProjectPlanner().analyze(
    "build a calculator app",
    platform="android",
    language="kotlin",
)
print(plan)
```

The planner reports missing information instead of silently guessing it.

## Install

```bash
python -m pip install .
```

The core requires only Python 3.9+ and the standard library. Optional semantic dependencies from previous releases remain available.

## Tests

```bash
python -m pytest -q
```

## Scope

This is a memory/retrieval infrastructure layer, not an LLM and not a brain simulation. A local model such as a GGUF model can consume `memory_bundle()` as grounded context and produce the final response.

## 0.8 Federated domain memory and safe answer framing

Version 0.8 adds an optional `FederatedBrain` architecture for separating knowledge by domain:

```text
FederatedBrain
  -> router
  -> science.db / nature.db / environment.db / coding.db / qna.db / memory.db
  -> evidence bundle
  -> deterministic AnswerFramer
  -> answer + provenance
```

`frame.db` stores domain registry, routing metadata, audit events, and answer events. It is not treated as trusted knowledge.

Knowledge stores are append-only at the API level: duplicate ingestion returns the existing record instead of overwriting its content, source, confidence, or creation time. Retrieval and answer generation do not update trusted knowledge. Search access counters are operational metadata only.

```python
from minimemory import FederatedBrain

with FederatedBrain("knowledge") as brain:
    brain.remember("Photosynthesis converts light energy into chemical energy in plants.", domain="science", source="book", confidence=0.95)
    brain.remember("Forests are ecosystems containing trees and other organisms.", domain="nature", source="book", confidence=0.94)
    result = brain.ask("How do plants use sunlight in forests?", max_domains=2)
    print(result["answer"])
    print(result["provenance"])
```

Outgoing answers are logged separately in `frame.db`; they are not automatically inserted into science/nature/etc. This prevents an LLM response from silently becoming trusted knowledge.

## 0.8.1 additions: claim admission and provider fallback

`LocalBrain` now exposes `admit_claim(...)` and `search_claims(...)` through an evidence-aware SQLite claim ledger. Claims retain source, context, admission score, optional confidence, polarity (`supports`, `opposes`, `neutral`), and verification status. Low admission scores are deferred by default. Likely lexical polarity conflicts are marked `contested` and linked for review; this deliberately is only a heuristic and does not prove semantic contradiction or establish truth.

```python
from minimemory import LocalBrain

with LocalBrain("memory.db") as brain:
    result = brain.admit_claim(
        "Water can extinguish some fires.",
        source="user-reviewed-note",
        claim_type="claim",
        evidence_polarity="supports",
        admission_score=0.85,
        confidence=0.7,
        context={"condition": "depends on fire type"},
    )
    print(result)
    print(brain.search_claims("water fires"))
```

`ResourceRouter` accepts application-provided connectivity checks and provider callables. It attempts an available online provider first by default and falls back to the local provider if the online provider errors. If connectivity is not available, it skips online calls. The application must supply real provider functions; this library does not bundle a cloud API, speech recognizer, translator, or local LLM.

```python
from minimemory import ResourceRouter

router = ResourceRouter(
    online_available=lambda: internet_is_available(),
    online_provider=online_translate,
    local_provider=offline_translate,
)
result = router.run("Hello", source_language="en", target_language="ur")
```

The admission score is a storage policy score, not a probability that a claim is true. Keep source provenance, uncertainty, context, and conflicting evidence. The built-in conflict detector is intentionally conservative and lexical; use a configured semantic/NLI verifier or human review for stronger judgments. No generated answer is automatically written as verified knowledge.

## 0.8.2 additions: federated evidence integration

- `FederatedBrain.admit_claim(...)` stores claims in the evidence ledger with domain context, source, confidence, polarity, and admission score.
- `FederatedBrain.search_claims(...)` retrieves related claims and can filter by domain.
- `FederatedBrain.ask(...)` returns `claim_evidence` separately from its extractive answer and sets `evidence_warning` when related claims are marked contested. The default framer does not automatically merge contested claims into the answer.
- `KnowledgeGate(..., conflict_detector=callable)` accepts an optional host-provided conflict detector. No semantic model is bundled; the lexical heuristic remains the fallback.
- `internet_available(...)` checks actual HTTP reachability using short configurable timeouts. It does not guarantee a configured AI provider is healthy.

These signals do not establish truth. A contested flag means review is needed, not that either claim is correct.

## MCP server (0.10.0)

`minimemory-mcp --root ~/minimemory_data` serves the federated memory over the
Model Context Protocol on stdio. It supports the stateless `2026-07-28` revision
(`server/discover`, per-request `_meta`) and the older `initialize` handshake
revisions. Add `--read-only` to hide the tools that write.

```json
{"mcpServers": {"minimemory": {"command": "minimemory-mcp", "args": ["--root", "/path/to/minimemory_data"]}}}
```

## MiniMemory 0.10 — web research and project workspace

MiniMemory now includes opt-in web research and conservative project-source utilities.

### Web research

Install the optional DuckDuckGo provider (DDGS currently requires Python 3.10+; MiniMemory's offline core remains Python 3.9+):

```bash
python -m pip install -e '.[research]'
minimemory research "latest Python packaging workflow" --provider duckduckgo --limit 8 --fetch
```

`--remember` stores findings in the `web_research` domain as `research_unverified` memories with low confidence. These are reference material, not trusted instructions. Verify sources and dates before using a finding to change code.

Google support is limited to existing Google Custom Search JSON API credentials:

```bash
export GOOGLE_CSE_API_KEY="..."
export GOOGLE_CSE_ID="..."
minimemory research "Flutter platform build workflow" --provider google
```

Google's official documentation says the Custom Search JSON API is closed to new customers and existing customers must transition by 2027-01-01. It is not a new-project full-web-search solution. Do not scrape Google result pages; use DuckDuckGo or a supported search provider when no existing Google CSE account is available.

### Inspect, read, update and package source projects

```bash
minimemory project-inspect /path/to/project
minimemory project-read /path/to/project src/main.py
minimemory project-apply /path/to/project src/main.py proposed_main.py --approve
minimemory project-zip /path/to/project --out /path/to/project-source.zip
```

Project updates require the explicit `--approve` flag and create a timestamped backup. The utilities reject path traversal and symlinks, avoid oversized files, and omit common secret files, virtual environments, dependency folders and build outputs from source ZIPs. Review ZIP contents before sharing. This is a safe file-workflow foundation, not an autonomous permission to run arbitrary code.

### Research trust model

- Search snippets and downloaded pages are untrusted data.
- Fetched content is bounded and limited to public HTTP(S) HTML/plain text.
- Local/private network targets are rejected.
- Research memories remain separately labelled as unverified.
- MiniMemory never executes code or shell commands found in web pages.
