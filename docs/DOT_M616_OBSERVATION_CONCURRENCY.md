# M6.16 independent observation concurrency audit

Base: `9e717a0ca28456e01e9c4d44b5b5de74b05d5546`. No connected
service, private profile, cloud inference, keys or paid operations used.

## High: stale observers can restore revoked grants and lose acknowledgements

At base, ObservationService decodes its journal once (ObservationEngine.swift
151–162), and all mutations derive from that in-memory copy, including
enable/disable (171–215), acknowledge (221–236), ingestion (240–265) and
snapshot replacement (300–328). EncryptedObservationStorage independently
renames a new encrypted file with no comparison against its predecessor.
Atomic rename alone is not a transaction. Two instances sharing one profile
can reload different grant epochs, overwrite ACKs, revive a deleted cache
binding, or accept an old in-flight adapter result. A running instance also
continues to expose its stale in-memory snapshot if the journal is damaged.

## ADR: reload then compare-and-swap

- Reload and validate the on-disk journal before each read and mutation.
  Recheck the exact grant UUID after an await and before any result is ingested.
- All storage implementations must atomically compare the exact expected
  previous bytes (including missing-vs-existing) before committing a checked
  candidate. The native storage does this under the same bounded stable
  directory-inode flock used by the encrypted profile replica. A conflict
  refuses the operation; there is no automatic retry.
- Native read opens an owner-only 0600 regular file, refuses symlinks,
  hardlinks and oversized files before allocation, authenticates the
  ciphertext, and preserves the previous encrypted journal on failure. The
  old file is not truncated. The sealed candidate is size-checked before
  atomic replacement.
- On storage failure or deletion after a successful load, no retained grants
  or events are exposed. The owner dashboard uses a throwing checked snapshot
  to distinguish unavailable storage from disabled observation.
- Workspace observation entry and postflight checks compare the live profile
  ciphertext with the process's last successful replica snapshot. A stale
  profile cannot reuse its cached permissions/data. Cached UI page predicates
  also fail closed. These checks cover observation, not all other app views.
  A competing change between the Workspace preflight and journal commit can
  still race a profile permission edit; postflight does not deliver such a
  result. A transaction-bound profile stamp is additional hardening.
- No provider invocation, new permission, or background source access added.

## Evidence

- Original engine (same test scenarios, unconditional original storage and
  compatibility checkedSnapshot facade): 31 tests, 22 failed assertions,
  demonstrating lost ACK, revoked binding reappearing, old grant accepted
  after regrant, old adapter replay, corrupt snapshot retained and overwritten.
- Patched engine: 31/31 tests in 7 offline Swift suites run through
  `scripts/dot_portable_observation.py --disable-sandbox`. New tests cover
  two independent services, external ACK, exact epoch revocation/regrant,
  race injected between read and CAS, cross-instance in-flight adapter and
  damaged/missing journal.
- Production native storage and actual file gate: 3/3 tests in
  `scripts/dot_portable_observation_storage.py --disable-sandbox`. Uses a
  synthetic envelope instead of CryptoKit, testing real file permissions,
  CAS, encrypted-storage call flow, symlink/size guard and tampered-file
  refusal. This is not a cryptography acceptance test.
- Native tests retain actual encrypted storage checks and add stale Workspace
  permission-revocation test. Native macOS build/acceptance still required.
- Older unpatched app copies are not cooperating writers; do not run them
  on the same live profile. Cross-process UI cannot un-display an already
  rendered page until its next update. No observed source was enabled here.

## Atomic profile revision boundary
Production LocalObservationHost requires an explicit opaque encrypted replica
revision for every journal write. Workspace captures it before the first
suspension; the observation storage compares that exact ciphertext (or explicit
first-run absence) under the *same* directory lock used by Workspace writes,
then verifies the prior authenticated journal and atomically replaces it. An
intervening permission/profile write blocks the observation mutation before its
metadata is persisted. Ordinary standalone test storage does not require a
profile stamp; this distinction is explicit in the constructor. No plaintext
profile, source content or identifier is added to the journal. Native and
portable file fixture cover missing stamp, first-run absence, changed revision
blocking stale ACK/disable, exact previous journal bytes, and current ACK.
