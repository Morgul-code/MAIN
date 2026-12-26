# Exact project inspection
`Покажи проект «Название»` displays one exact case-insensitive project (no
fuzzy title, no other project). `Автопилот: разбери проект «Название»`
restricts the local agent to read_projects and finish. The trusted host selects
one exact project using the owner-supplied title, not a model argument.
The result includes title, status, counts and up to six safe step titles
(open steps first); no goal body, decisions, stored files, linked records,
chat transcripts or cloud transfer. The ordinary project list remains counts
only. A linked follow-up re-resolves the same project under current profile,
grant and revision, never silently broadens to other projects or connectors.
Malformed/ambiguous names, denied grant, absent project, confidential mode
and remote database fail closed; no automatic mutations.
