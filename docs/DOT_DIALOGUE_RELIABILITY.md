# Conversation reliability — M5 early core repair

- Explicit appointment requests with a date and time now open a local draft. The draft asks for missing duration and optional travel in both directions. It can be cancelled, expires after ten minutes, and does not invent a missing time. The actual booking still requires the existing local review and commit.
- Outward and return travel are separate. Older symmetric bookings retain their meaning when the new optional return-travel field is absent. Planning, conflicts, load, summaries and the booking widget use the actual return duration. Do not edit asymmetric bookings with older app versions.
- An explicit request to remember a literal, non-sensitive fact is resolved locally, without sending it to the selected external model. If ordinary automatic memory is enabled, it creates a real device-only receipt; otherwise it creates a reviewable proposal.
- Unsupported model claims of completed work or saved memory are blocked. A suggestion or an ordinary model answer is not proof of persistence.
- Intent handling is bounded; unfamiliar phrasing may require clarification. This change does not establish M3.3 independent memory retrieval acceptance.
- Linux portable verification: 21 dialogue/appointment/receipt tests, 128 retrieval tests, 14 Gemini contract tests and the independent planner oracle passed. Native SwiftUI, signed application, IPC and actual Keychain verification still require the macOS run. Native smoke coverage includes a local multi-turn appointment with an external model selected but unconfigured.
