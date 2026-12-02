# Shared data

- `programme_sources.json` — the programme-guide registry shared with Earth Radio Map
  (providers, stations, matching rules, genre map; verified 2026-12-02).
- `intent_schema.json` — the JSON schema of the Ask AI "Programme & schedule" intent.

Both are embedded into the core package by `tools/gen-programme-sources`
(`packages/maprisma_radio_core/lib/src/programme_sources_data.dart`); a core test checks
that the embedded copy matches these files. To drop a provider, remove its block (and its
stations) here and run the tool again.
