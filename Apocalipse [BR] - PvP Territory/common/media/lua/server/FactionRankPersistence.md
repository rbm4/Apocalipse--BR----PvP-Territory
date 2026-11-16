# Faction rank persistence

`FactionRankPersistence.lua` selects faction **ranking** storage at server startup.
Zone ownership, capture progress and other territory systems keep their existing
GlobalModData storage. Vehicle Claim System and external consumers are separate.

Without active mod ID `APOCALISEBR_PACK`, ranking uses native GlobalModData and the
existing `FactionControlRank.txt` export/import behavior. No pack require, SQL,
credentials or patched Java APIs are needed on public servers.

With the pack active, the factory requires its server-only `ApocBR/Entities`
facade and validates connectivity/schema through an asynchronous document load.
The startup banner identifies the selected path; only `POSTGRESQL ACTIVE` or
`MIGRATION COMMITTED` confirms database readiness. Missing/outdated bridge or
schema errors pause faction scoring with an explicit `BLOCKED` log. Transient
startup/write failures retry at five-second intervals, at most five attempts.
An admitted request waits for its callback; no second request is issued while it
is in flight. Completions and retries run through `OnTickEvenPaused`.

The engine owns server/world scope. Document `PvPTerritory.FactionControlRank.v1`
uses the existing `mod_data.entity_document_state`, `entity_document_record` and
`mutate_entity_document` contract (V54 and the updated entity bridge):

| Collection/key | Payload | Mutation owner |
| --- | --- | --- |
| `factions/<faction name>` | `{points}` | `UpdateControlPoints` |
| `meta/checkpoint` | `{version: 1, lastUpdatedRealTimeHours}` | Same scoring transaction |

On `NOT_FOUND`, a bounded startup import copies **all faction scores** and their
checkpoint from native `FactionControlRank`, in one revision-zero transaction.
An empty legacy state still creates the checkpoint initialization marker.
Database state always wins on subsequent starts; records are never merged with
legacy values. An import conflict reloads the winning database state. Legacy
GlobalModData is retained untouched as an operator recovery copy, and is not
updated in PostgreSQL mode. Removing the pack therefore exposes that old copy;
it does not automatically export current PostgreSQL scores back to native data.

Gameplay scoring waits for startup/import acknowledgment, and while a write is
in flight. Elapsed-minute scoring resumes from the in-memory checkpoint after
acknowledgment. Only changed faction keys plus their checkpoint are submitted;
idle updates issue no SQL and do not serialize the faction collection. Ranking
order remains derived. PostgreSQL mode does not read/write the `.txt` ranking
export or publish ranking to GlobalModData. Territory zone reads remain native.

Runtime batches allow at most 255 affected factions plus one checkpoint. Initial
import allows 99,999 factions plus one checkpoint, subject to bridge payload/key
bounds. Exceeding bounds fails explicitly. Transient/ambiguous writes reuse the
identical revision, mutation ID and body; the SQL mutation contract deduplicates
the last committed batch. Conflicts and invalid data block scoring instead of
overwriting SQL or falling back to a stale native copy. Pending memory is not a
durable journal: process failure before commit can lose the pending accrual;
restart loads the committed checkpoint. Native world saves and PostgreSQL do not
share a transaction. Multi-process ownership of one server/world is unsupported.

No PostgreSQL installation/adoption guide is provided here yet. The server patch
project will host the launcher and installation instructions:
https://github.com/rbm4/apocalipsebr-zomboid-patches.git

ApocaliseBr server platform: https://plataforma.apocalipse.cloud/

## Local verification

From the repository root, run `py -3 tests/run-faction-rank-kahlua.py` using the
local game JAR and patch fixture support. Override `--patch-tools` and
`--pack-server` for alternate source locations. The fixture executes the production
factory, rank logic and pack facade in the installed game's Kahlua runtime with a
detached asynchronous database double. It covers native behavior, migration,
existing/empty SQL state, conflicts, ambiguous acknowledgments, bounded retries,
payload bounds and mutation preparation with thousands of unrelated factions.
It does not prove live PostgreSQL connectivity or deployed schema compatibility.
