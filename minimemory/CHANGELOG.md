## 0.10.0

- Added optional DuckDuckGo and legacy Google CSE research providers.
- Added bounded public-page extraction and unverified research memory records.
- Added project inspection, safe source reads, approved file updates with backups, and secret-aware source ZIP packaging.
- Added path traversal, symlink, private-network, and binary-file safeguards.
- See the root enhancement notes for Cortex terminal and CI changes.

# Changelog

## 0.7.0
- Added `AssociativeMemory` with semantic and episodic memory types.
- Added optional embedding-aware multimodal-ready recall.
- Added entities, aliases, relationships and memory links.
- Added conservative episodic-to-semantic consolidation.
- Added programming terminology storage and seed dictionary.
- Added reusable code-component storage with dependency/provenance/license metadata.
- Added deterministic project planning helper.
- Added `LocalBrain` facade for local applications.
- Added health/stats and expanded tests.

## 0.8.0 — Federated Domain Memory

- Added `FederatedBrain` for domain-aware routing across independent SQLite knowledge stores.
- Added `DomainStore` with append-only knowledge ingestion and deterministic lexical retrieval.
- Added SQLite FTS5 candidate indexing when available, with a standard-library fallback.
- Added `frame.db` for domain registry, routing metadata, answer events, and audit events.
- Added `AnswerFramer` for deterministic extractive multi-domain answer composition.
- Added provenance to every federated evidence result.
- Added protection against outgoing-answer contamination: framed answers are logged separately and are not inserted into trusted domain stores.
- Added legacy SQLite import without modifying the source database.
- Added federated CLI commands for remember, Q&A, ask, health, and legacy import.
- Added cross-domain, immutability, health, CLI, and migration tests.

## 0.8.2 — Federated evidence integration
- Integrated the claim/evidence ledger into `FederatedBrain` using separate tables in `frame.db`; existing domain memory APIs remain intact.
- Added `admit_claim()` and `search_claims()` to federated memory, domain context tagging, and claim evidence/warning metadata in `ask()` results.
- Added optional host-supplied conflict detection; the lexical heuristic remains the fallback and neither method proves truth.
- Added `internet_available()` HTTP reachability probes with configurable endpoints and bounded per-probe timeout; this checks internet reachability, not the health of any specific provider.
- Expanded regression tests for federated integration, conflict detector hooks, and connectivity probes.

## 0.9.0
- Added `minimemory-mcp`, a dependency-free stdio MCP server (2026-07-28 and legacy handshake revisions).
- Fixed federated search leaving an uncommitted write transaction (other processes saw "database is locked").
- Fixed unclosed SQLite connections in `MemoryQA` and `SQLiteBackend`.
- Fixed `KeyError` for domain names needing normalisation; custom domains now reload on open.
- Fixed duplicate `remember`/`upsert_entity` erasing stored metadata.
- Fixed false conflict flags between two negated claims.
- Fixed `~` paths, FTS index not built for existing rows, legacy import creating an empty source file.
- Query embedding is computed once per recall.
