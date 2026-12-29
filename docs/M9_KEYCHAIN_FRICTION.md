# M9 — reduce repeated confirmations

Reported symptom: the macOS login Keychain prompt appeared for MAIN's
Todoist and Gmail profile-scoped services. These are operating-system
authorization windows, not SwiftUI confirmations. Source inspection found
that opening Todoist read the credential twice plus a pending-write
marker; opening Gmail restored a saved credential interactively.
Gemini/OpenRouter also loaded keys on automatic model restoration.

## Changes

- Separate explicit interactive retrieval from passive lookups. The
  query-scoped `kSecUseAuthenticationUIFail` requests no UI for passive
  Todoist status, automatic Gmail/Gemini/OpenRouter restore, agent read
  revalidation, and search-key revalidation. A failed read is not treated
  as a missing credential. No keychain ACL or access group is changed.
- Todoist reads its status once, not twice; if access is unavailable,
  its write toggle is disabled and the UI offers explicit reauthorization.
  A pending operation remains gated independently by its durable marker.
- Keep the existing signer pin; if no explicit pin is present, reuse exactly
  one valid preexisting certificate named MAIN Local Signing. Multiple
  matches or an invalid configured pin fail closed. Ad hoc stays available
  when no such certificate exists or when explicitly chosen.
- Creating selected local copies of Todoist tasks and calendar events is
  now one click; no second modal. The existing eligibility, profile,
  deduplication and conflict guards are unchanged.
- Keep confirmation of externally consequential actions, ambiguous
  prior writes, deletion/overwriting, private cloud transfers, payment
  and first-time OS permission. No credentials in plaintext.

## Acceptance

Portable fixtures: nine signing selection cases; shell syntax, privacy and
Git diff checks. Native targeted tests: KeychainReadModeTests,
TodoistKeychainTests, GeminiKeychainTests and OpenRouterKeychainTests.
A physical Mac acceptance is still required: close the app, rebuild twice
with the same actual persistent signer, reopen three times, navigate into
Gmail/Todoist with a synthetic or already authorized credential, switch
providers, verify normal authorized reads and no unexpected SecurityAgent
windows, then verify locked/denied credentials fail closed and the explicit
recovery button works. Native CI alone cannot reproduce a real user's
historical ACL; the screenshot's precise cause (old signing identity,
locked keychain, or OS behavior) is not established by source inspection.

Apple documentation: https://developer.apple.com/documentation/security/ksecuseauthenticationuifail
https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains
