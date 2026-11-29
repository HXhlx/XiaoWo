# @omi/note-shared

Internal ESM source package for note citation repair and transcript source IDs,
owned by the Windows/Linux desktop app (`desktop/windows/note-shared`).

Import the two entries through the package exports:

- `@omi/note-shared/note-citations.mjs`
- `@omi/note-shared/note-sources.mjs`

Each entry exposes its `.d.mts` types. `note-sources.mjs` also carries the display
helpers every client uses: `presentableNoteSection` (repair a section and promote the
inline citations it removed to source IDs, as macOS `presentableSection` does),
`presentableNoteText` (titles, action items, events) and `noteTranscriptIDs`.

The desktop app bundles this package from source through the aliases in
`electron.vite.config.ts` / `vitest.config.ts` / `tsconfig.web.json` rather
than a lockfile dependency; it is plain ESM with no build step or dependencies.
The language-neutral fixture remains at `contracts/note_citation_contract.json`.
