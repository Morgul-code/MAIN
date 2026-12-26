# Combined M5 preview

Two-parent integration of core `629bf86` and UX `ad58330` (common base `fd48698`). Neither source branch nor `main` is rewritten.

- Preserved the UX branch's persistent rail, responsive library, archive/reopen, calmer theme, grouped journal, direct dictation send, turn-based voice loop, and optional Piper voices. The original signed build path remains the default.
- Preserved the core appointment draft, separate outward/return travel, exact local fact saving, and unsupported-result guard. The appointment check exercises actual signed local IPC; the prior core build passed 378 + 22 tests.
- Integrated local ChatGPT memory preview in the adaptive memory panel, pinned Qwen3.5 4B and 9B in settings and the chat's model menu, and Todoist read/selected local copy in the visible Services navigation.
- Kept diagnostics out of the default provider choice. Calendar and Gmail are clearly marked simulated; Todoist reads only on explicit request with the owner's local token.
- Existing user opt-ins remain in effect. Archive auto-save can be enabled in the chat rail's archive settings; private chats and protected local action/context pairs are excluded from cloud transcript replay. Voice conversation mode requires explicit start.
- Native UX and core branch test reports are evidence about those separate commits. Combined native build, signed application tests, interactive Mac UI/audio and live Todoist access must be verified separately. No paid services or actual imported personal data were used in these development checks.
