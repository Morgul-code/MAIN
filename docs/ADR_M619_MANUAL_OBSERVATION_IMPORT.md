# ADR: manual mobile and finance metadata import

Status: implemented in isolated candidate; not a live device or bank connection.

The user manually provides a small versioned text envelope (strict ASCII, at most
8 KiB and 32 rows). The only accepted row types are `deadline <observed UTC>
<due UTC>` (mobile and finance) and `appointment <observed UTC> <start UTC>
<end UTC>` (mobile only). The first line is `MAIN-METADATA-v1`; timestamps
are their exact canonical ISO-8601 UTC second representation, e.g.
`2027-01-15T00:00:00Z`. No transaction, amount, account, device identifier,
message, location, title, external ID, or arbitrary payload is accepted.
Observation date must be no more than 30 days old, never future; deadlines and
starts must be within 365 days of observation and meetings at most seven days.

There is no automatic access, file scanning, login, network, LLM or action.
Use Observation dashboard → Телефон и финансы · ручной импорт; separately
opt in for each source and examine the typed preview before saving. Equal
metadata signals deduplicate; count is not count of underlying transactions
or meetings. Different observation times are distinct observed revisions.
The user may acknowledge only the displayed pending rows or revoke and clear
a source independently. Missing entries imply nothing about settlement,
cancellation, or absence. An acknowledged event remains acknowledged until
trimmed by the bounded journal; this is not a permanent audit log or reminders.

The workspace refuses networked/confidential profiles, blocked memory or any
blocked category. The actor matches the exact grant generation and scope and
writes only with the current encrypted profile revision under the established
CAS mechanism. IDs use the existing profile-keyed HMAC, separate scope per
source, no raw source identifiers. Both source sections discard unsaved input
and preview on profile/generation/permission change or disappearance. Review
and acknowledgment are local only. No stream of financial transactions or
phone notifications is inferred. Manual file import is intentionally text
paste, not a document picker, to avoid reading arbitrary files.
