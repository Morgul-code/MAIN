# ADR: explicitly reviewed new-document creation (M6.19)

## Decision

In the existing local engineering inspector, the owner can select a project and
one real directory, type a new simple one-extension Markdown or plain text filename
and 1–16384 UTF-8 bytes, review the exact text, full selected local folder,
byte count and SHA-256, then click a separate explicit creation action.
No model invocation, shell, arbitrary path, source/config/script creation, or
external transmission is connected to this operation.

The Workspace host checks profile, project revision, in-memory generation and
encrypted replica epoch; the final operation holds the same directory lock as
profile writes and checks exact persisted ciphertext before opening an output
file. The inspector binds an ephemeral preview to its scope, owner-confirmation,
profile, generation, exact filename and bytes. Refresh, revoke, edit, or replay
invalidates the preview.

Before creation the selected root is reopened component-by-component with no
symlink following and compared to the pinned directory device/inode and full
metadata revision. Only owner-owned, non-group/world-writable roots qualify.
An absent root-level target is checked with fstatat(AT_SYMLINK_NOFOLLOW);
openat(O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) is the authoritative
no-overwrite check. No executable permissions granted; initial mode is at most
0600. Exactly one bounded write plus fsync and descriptor readback verifies the
bytes before a receipt; final path identity is checked. Existing regular files,
symlinks and hardlinks never open for writing. The session closes after creation
begins. Receipt is volatile, not memory or conversation content.

## Limitations

This is exclusive *creation*, not atomic replacement, external editor execution,
or arbitrary filesystem access. File contents may be visible during the bounded
write, and an I/O failure may leave a new empty or partial document. We deliberately
do not retry or unlink: POSIX does not provide an atomic compare-inode-and-unlink
operation, so automatic rollback could delete another process's file. The owner
gets an explicit uncertain-result diagnostic and must inspect the selected folder.
An unrelated process with equivalent OS rights can rename a directory after a
check or modify a file; pinned descriptors prevent following substituted links
and final checks detect observed changes, but cannot provide total isolation.
No claim of immunity to arbitrary noncooperating same-user filesystem races.
Content screening is conservative, not proof of secret absence; do not choose
confidential folders. No personal data and no real selected folder used in tests.

## Tests

Synthetic owner-only temporary folder: preview leaves no file; exact text/receipt;
replay and unapproved actions denied; stale generation/profile/text/refresh;
hidden/traversal/executable/config/secret/oversize input; existing symlink/hardlink,
raced destination, directory metadata change and renamed/replaced root.
Native SwiftUI and CryptoKit integration requires Mac CI.
