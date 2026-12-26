# M5.1 — ChatGPT memory preview / local import

ChatGPT account login is not a permission grant to read its conversation or saved-memory archive. The user can retrieve their own export via [OpenAI's documented data export](https://help.openai.com/en/articles/7260999-exporting-your-chatgpt-history-and-data). Unzip locally, then in MAIN open **Память → Импорт из ChatGPT…**.

- Pick an extracted conversations JSON (including numbered files) up to 64 MiB. Only active-branch user-authored text messages are inspected, with their original timestamps. Edited-away branches, assistant and tool messages, attachments and ambiguous statements are not imported.
- Alternatively paste a reviewed memory list (one line per fact); this is how saved-memory lists can be transferred when the history archive does not contain them. The preview never treats its text as commands. Obvious secrets/links/identifiers are skipped, but this is not a comprehensive sensitivity detector.
- Select only current and relevant facts; default is no selection. Each candidate displays source conversation and date in the preview. At most 200 distinct rows are presented per file. The report shows skipped messages, repeated candidates and rows beyond the cap. A second numbered file can be opened separately.
- A single confirmation appends selected rows as device-only reported memory, in one encrypted replica write. Duplicates are skipped, and existing facts are not silently replaced or changed. Permission or storage failure aborts the batch. No model/API, no external memory transfer, no new tasks.
- Imported history is **not** a ChatGPT transcript viewer, and does not guarantee every possible memory was extracted. User-curated memories and conversation-derived candidates are distinct provenance sources. A reviewed list is preferable for richer or updated personal context.
- Portable parser checks: six test functions (including nine parameterized cases) passed. Native Workspace checks cover persistence, visibility isolation, deduplication and rollback on denied grants; macOS UI/build are separate verification.

The UX branch can retain the standalone MemoryImportView entry and place it in the redesigned memory navigation without changing the import core. No real exports were used to develop/test this feature.
