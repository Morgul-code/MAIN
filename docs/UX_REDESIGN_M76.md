# M7.6 — focused workspace redesign

Design problem: frequent tasks competed with settings and developer controls. This revision changes layout and hierarchy, not the underlying provider, authorization or storage logic. Four local cyberpunk palettes and motion settings remain unchanged.

| Area | Before | Now |
|---|---|---|
| Chat | Five top-toolbar controls, provider repeated, tiny quick chips, one crowded composer row. | Actual model menu, concise header, secondary commands in named accessible action menu. Larger action cards on the welcome page, separate full-width multiline input and tools toolbar; clear send label. |
| History | Repeated all-caps assistant labels, oversized user bubbles. | Explicit user/model labels, restrained avatar, readable text measure and spacing; all receipts, source details, copy and speech controls retained. |
| Navigation | Nine similarly weighted rows ahead of history. | Daily planning links, compact utility grid, mission/inbox menu; one active route; chat search/history remains scrollable, pinned new chat and accessible settings footer retained. |
| Today | Schedule before frequently needed next action. | Immediate task/plan actions and next-step section before the schedule; compact empty states without implied missing data. |
| Tasks / module lists | Two header rows, equal button-like filters. | Adaptive single header with list/overview and local status, actual result counts per task scope, selected tab underline and quiet rows. |
| Plan | Flat week entries and review before schedule. | Day grouping in week view, schedule first, separate weekly review, quiet timeline rows. |
| Services | Repetitive descriptive cards. | Each card has capability, explicit action and short boundaries; simulator tools remain separate. |

All original interactions, disabled checks, draft/voice logic, model menu choices, review/confirmation barriers and provider status details are preserved. No new external access, no API calls, no files or account changes.

Native visual audit command: MAIN.app/Contents/MacOS/MAIN --ux-audit --themes --modules --redesign. Existing 32 snapshots plus 4 new synthetic empty/history captures at wide and narrow, verifying draft and conversation identity survive resizing. Visual review and native regression are separate from physical user acceptance; real cloud accounts and microphone are not used.

Visual audit refinement: narrow welcome uses short action rows so all three quick starts remain visible; Today puts next action above a compact, responsive stat strip; disabled send remains legible. Sidebar section title fits the narrow rail.
