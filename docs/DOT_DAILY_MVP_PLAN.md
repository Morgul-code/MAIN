# MAIN: practical daily-use roadmap (proposal, 26 Dec 2026)

The original [ROADMAP](ROADMAP.md) remains authoritative for formal M3.3
acceptance, external integration and personal-data admission. The owner
wants one useful Mac app now, not a series of experimental screens.

## Delivery track: one Mac, no new subscriptions

1. **One working signed app**: develop on dot/m33-independent, run the
   separate client from its own project directory. Keep other branch builds
   untouched; do not merge or delete profiles without owner approval.
   Verify same-build reopening and stable signing across updates on the Mac.
2. **Ordinary model picker**: Gemini 3.5 Flash-Lite, 3.8 Flash, current
   ChatGPT-enabled models, local Qwen and mock. Local saved key, explicit
   free-tier permission, no automatic requests or paid fallback.
3. **Local history**: manual save for both providers; opt-in autosave of
   ordinary completed turns in an encrypted bounded archive. No automatic
   replay of archives to a provider. Then design named persistent chats
   with explicit safe resume and export/deletion, after storage audit.
4. **Practical local modules**: tasks/plan, university grade forecast,
   career pipeline, grappling log, goals, weekly review, priorities and
   focus timer. These already have deterministic implementations. Run the
   independent Mac audit for local real-profile security, recovery, isolation,
   and stable signing before approving real personal data.
5. **Daily quality**: inspect actual usage with consent; fix usability and
   reliability first. Voice/interruptions, notifications and macOS menu (M4)
   can be developed on synthetic inputs in parallel, not represented as a
   formal M4 or production-data release before prerequisite gates.

## Owner's independent Mac audit, 26 Dec (f25c5d8)

92/92 local profile-focused tests and two signed builds passed; same-build
restart passed. After rebuild SecurityAgent took approximately 43 seconds.
The owner identified shared ordinary-profile Keychain service and lack of
visible Gemini send consent as remaining blockers. Local preview only.

Next batch addresses these findings:

- New `private/daily-v1` directory, per-directory scope plus persistent
  random profile marker, distinct Keychain services for storage keys,
  ChatGPT and Gemini. Existing legacy `private/m1-lab` and all old key
  items remain untouched. Opening another directory or copying just a marker
  cannot use the original profile keys. Missing marker with existing data
  refuses rather than replacing keys. A fresh preview starts empty; old
  data is not lost or automatically migrated. Gemini key can explicitly
  be copied into the new credential item.
- Stable signing opt-in requires exact SHA-1 fingerprint of a valid
  certificate and explicitly sets/verifies an invariant code requirement
  (bundle identifier plus certificate leaf). Does not change certificates,
  grant broad access or weaken Keychain ACL. Old grants may still need one
  authorization for the fresh item. Owner must verify three reopens and
  two rebuilds under the same signer; no claim of success until confirmed.
- Gemini main-chat send prepares exact serialized text including retained
  earlier turns; no network before a preview and explicit approval. The
  approval is bound to the exact content, model and credential session,
  consumed before HTTP; errors, cancellation and edits never reuse it.
  The UI presents the review in the normal chat, not a separate lab.

Native tests for the directory-specific namespaces and Gemini approval are
synthetic; live signed-Mac verification and real data admission remain open.

## Separate research track

M3.3 remains failed on independent memory search sets. Do not tune expected
answers or lower thresholds. Historical 79/90 is near the old threshold but
the fresh Aster/Birch sets show genuine compound and refusal failures.
A stronger model can interpret queries; exact value, permission, and
operation verification stay local. Keep free-tier Gemini away from real
personal memory. Further independent corpora, source semantics and a
stronger cloud provider are separate experiments. No production calendar,
email, network sync, hosting or costs without separate approval.

## Independent Mac audit

Codex may review the clean independent checkout, but should not edit the
same files, main, keys or real profile; verify stable signature, process
restart, encrypted storage, local modules, backup and restoration using an
isolated synthetic profile. Report practical release blockers rather than
repeat the retrieval study. The owner can test ordinary nonpersonal chat
while that audit runs.

Owner's 16:24 feedback: repeated Gemini approval modals make daily chat
unusable. He explicitly prefers ordinary send in the authorized session,
with the exact outgoing review optionally available via an eye button or
mandatory-review toggle. The one-use approval is still bound to the exact
request. This changes the earlier consent UX criterion with the owner;
private data admission and automatic memory prohibition remain unchanged.
