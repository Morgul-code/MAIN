# Engineering inspector Darwin fixture compatibility

## Observed issue

Native M6.12 CI produced EngineeringReadIssue.unsafeRoot for all six real synthetic-directory tests, while release/restart and Linux POSIX tests passed. No native trace identified the exact rejected component.

The earlier fixture used FileManager.temporaryDirectory.resolvingSymlinksInPath(). Apple documents that NSURL's symlink-resolution property can strip the leading private directory designator when the shorter pathname exists ([Apple Foundation documentation](https://developer.apple.com/documentation/foundation/nsurl/resolvingsymlinksinpath)). On macOS that can yield the conventional var alias rather than a literal real-directory path, which correctly fails our component-by-component O_NOFOLLOW checks. This is a documented mechanism consistent with the failures, not an independently observed native trace. Apple also documents that NSURL.path strips a trailing slash ([path documentation](https://developer.apple.com/documentation/foundation/nsurl/path?language=objc)); directory URL representation may nevertheless differ across Foundation versions.

## Change

- All read, patch, analysis and advisory native tests use a shared test-only EngineeringInspectorFixture. On macOS, create a unique synthetic owner-only directory below the current user's home using exclusive mkdir; on Linux, use system temporary directory. Resolve only that freshly created test project through libc realpath, not Foundation symlink resolution. Before passing the actual returned URL to production code, verify strict lexical policy and every absolute ancestor with lstat (directory, not symbolic link), plus final owner/mode. If the canonical representation is itself disallowed but the original fixture path passes exactly the same checks, use that real original path. Otherwise report only a safe fixture failure, clean the unique synthetic base, and do not weaken the inspector.
- At the real picker URL boundary, accept at most one explicit trailing directory-hint separator if hasDirectoryPath is true, then use unchanged strict rootComponents. Double separators, dot/traversal, hidden/credential/system/broad roots, symlinks, cross-device descendant checks and owner restrictions remain prohibited. No production realpath, resolving/standardizing path, symlink following, root alias substitution, or read/write scope expansion. Raw relative/absolute path policy is unchanged.
- All temporary fixtures are scoped to their unique test directory; no existing project/user files are read or modified. Existing symlink ancestor, nested symlink swap and hardlink regression tests remain present.

## Verification

Exact Linux Swift 6.4.2 combined advisory/read/patch/analysis suite: 32/32 passed, including new pure directory-hint test. Earlier standalone read/patch suite: 18/18 passed. Actual repository privacy check passed. Native macOS rerun is still necessary to confirm the documented likely cause and validate Darwin fixture path representation; this patch does not make unsupported assertions about native success.
