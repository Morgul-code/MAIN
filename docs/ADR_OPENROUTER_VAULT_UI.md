# ADR: OpenRouter credential and free catalog settings

Use a distinct profile-scoped, non-synchronizable macOS Keychain generic-password item. No migration from another provider, no automatic loading, no credential in Workspace/export/history or diagnostic output. A secure entry field accepts a key explicitly; session-only use leaves the saved credential unchanged. Save first accepts the key in the provider, then persists; storage failure is clearly shown as session-only, never as successful persistence. Explicit removal disables the in-memory credential before erasing the saved item and distinguishes deletion failure.

The owner opens provider settings, inserts a key, chooses **Сохранить на Mac** or **Использовать в сеансе**, then presses **Проверить подключение и модели**. Catalog selection uses only the validated provider catalog, with usage counters and errors. The containing screen must restrict configuration during confidential/lab mode, active requests or unfinished drafts, and reset the dialogue when the key/model changes. No real API key or live connection is used in the test fixtures.

Keychain profile isolation and lifecycle are tested using synthetic credentials. Native SwiftUI / Security integration must be verified by the parent macOS workflow.
