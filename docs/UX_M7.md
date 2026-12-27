# M7 — everyday workspace redesign
Design intent: dark indigo shell, violet selection and yellow action / attention; content hierarchy and legibility before decoration. No network/integration permissions or destructive operations changed.

| Screen | Before | After |
|---|---|---|
| Tasks, memory, study, career, sport | Overview hidden in icon/toolbar; generic add button; crowded filters | Persistent named List/Overview (task Priorities) switch, domain-specific create label; adaptive heading; visibly selected list buttons; direct memory-import action with original privacy guard |
| Dashboard / module overviews | Nearly every card tinted and create buttons span page width | Quiet neutral surfaces, color reserved for meaningful emphasis; shared heading with compact primary action; page measure and responsive stacking |
| Today and plan | Wide visual measure, schedule and supporting tools blend | Consistent page width; schedule, work rhythm, long-term plan headings; natural-width controls; clear focus timer and semantics |
| Goals / projects | Full-width content with weak row affordance | Consistent page width, goal steps are full-width hover controls; unchanged review and selection actions |
| Services | Four full-width settings-like blocks plus exposed diagnostic output | Responsive catalog of entire clickable service cards; explicit labels; simulator journal under diagnostics disclosure |
| Gmail | Equal prominence for refresh/compose; observation settings compete with inbox; heavy message frame | Compose primary, refresh secondary; optional observation panel, visible selection and divider in inbox, quiet reading background and clear empty state |
| Calendar | Native default button styles; dense tiny calendar pills | Common action hierarchy; observation options grouped; increased event-label size and reduced calendar card excess height |
| Sidebar | Navigation and chat archive largely equal visual hierarchy | Named workspace region; clear active navigation accent and accessibility selected state |

The existing confirmation/review, disabled, confidentiality, data provenance, and service guards remain in their original handlers. No change to model providers, storage or domain semantics.

## Verification
- Linux: Swift compiler parse and privacy checker; offline planner/project/calendar regression recommended.
- Native: existing release/test/restart workflow plus `MAIN.app/Contents/MacOS/MAIN --ux-audit --modules` for screenshots of 12 views using the actual Content root at 660×540 and 1040×720 and Esc navigation. Disposable local profile and synthetic records only. No microphone or external-service sheet is opened.
- Native output and visual inspection must be reported separately; successfully creating PNGs is not evidence that they were inspected.
- Remaining manual: split-detail narrow width, list/overview and menu keyboard activation, live Gmail and Calendar sheet layout (no accounts in CI), actual user's Mac appearance, voice/chat screens changed by other branches.
