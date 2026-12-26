# Combined daily preview: M3.4 and M4.2

Inputs: M3.4 QA branch 2f0b1d3 and independently published M4.2
3e25758 (common base be3145e). No changes to main, voice-m4,
dot/m33-independent or multimodal-m42.

- Preserve the exact ordinary Send consent, scoped local memory display,
  shared typed local action proposals, day overview and signed IPC
  lifecycle test.
- Preserve attachment import, clipboard/drop support, image/document
  payload and exact approval binding, bounded encrypted archive,
  cancellation behavior, local Piper and system voice fallback.
- Separate modes: an attachment-bearing message is an ordinary analysis
  request, never a source of executable action parameters or automatic
  memory. Explicit local actions / day / memory must first remove
  attachments. A blocked request preserves the draft and files. A
  structured action request cannot include images or documents.
- For optional Piper installation use the separate owner-invoked script
  described in M42_MULTIMODAL.md. Models and Python environments are not
  Git files; a merge does not copy them between local worktrees.

Native tests include the combined behavior in DailyGeminiSendTests
plus the original attachment and voice suites. The portable Gemini mock
tests use an explicit empty-file stub: no claim of native image or PDF
handling on Linux. Native signed build, app restart and attachment smoke
must separately be checked. Live cloud quality, real mic/playback and
formal independent M3.3 acceptance remain outstanding.
