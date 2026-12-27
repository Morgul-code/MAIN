# M8.1 · Native engineering agent in MAIN.app

Open **Projects → Инженерный агент**. This sheet is separate from chats, personal memory and the older engineering simulation.

- Pick one allowed folder; MAIN scans metadata only, shows exact relative Python filenames, sizes and omitted entries. Review the selection and explicitly press READ to read source and create isolated copies.
- Choose repair/change, synthetic numeric model or one already-running pinned local Ollama model, limits for attempts/commands/time/model reservations. Supply a separate 12–254-byte journal phrase. Shared CLI/UI PBKDF2 derives the independent key; there is no profile Keychain, stored passphrase, cloud route or model call before RUN.
- Review actual analysis, working directories and the exact fixed build/test argv (expand the disclosure). RUN is a one-use approval for the visible selected scope, current counters and up to 15 minutes. No shell, dependency install, arbitrary commands or automatic provider fallback is available.
- Inspect actual process receipts, manifest digests, exit/signal, durations and assertions. Pause/cancel obtains the actual stop outcome; answer a model question and then explicitly RUN again. If completion is unknown, the task remains uncertain and cannot run again. Closing/revoking the sheet prevents new commands, and active work cannot be interactively dismissed. A terminal unknown result can be explicitly closed without claiming completion.
- After verified build and nonempty passing tests on the same manifest, review exact diff and SHA-256. ACCEPT/REJECT are separate local decisions. EXPORT creates a new private review.patch beside the journal, with exclusive atomic publication; no apply, commit, push or edit of original source. A green unmodified project has no diff to accept.
- To reopen a journal, choose the same folder and review its metadata, enter UUID and phrase, press READ. The encrypted journal is loaded only with that phrase; the original manifest must still match. No prior RUN permission is restored. The user must approve a new RUN. CLI-created journals are compatible with the same key derivation and format. The journal lives in /private/tmp/MAIN-M8-UUID, so macOS can remove it. Source copies are removed when closing normally; crash residue may remain.

## Limitations

This is **not a general coding agent**. The unchanged M8 core permits only a very small numeric Python 3.9 profile, fixed macOS sandbox-exec driver/CLT interpreter, at most 32 source/test files and 96 KiB total. It cannot build arbitrary repositories, Swift/Go/JS projects, install packages, run arbitrary tests, write originals or use cloud models. A local selected model must already be running with the exact pinned digest; its real quality requires user testing. Separate journal key loss cannot be recovered. The existing M8 isolation/attestation/RSS/same-UID/rollback limitations remain.

## Synthetic checks

Native EngineeringAgentCoordinatorTests exercise the same trusted host methods as the sheet. No real account/project/credential is used. Use the signed release app's --check-m81 diagnostic to render narrow/wide plan and verified screens, execute a disposable numeric red→green task and export its exact diff, with byte-for-byte unchanged originals. The diagnostic exits without opening a daily profile and writes only synthetic screenshot PNGs beside the bundle under artifacts/m81.
