# ADR M6.11 — advisory model routing, not autonomous transport switching

## Context

MAIN has provider-neutral routing policy, local model discovery with pinned
Ollama digest checks, and free-only OpenRouter with a live catalog and durable
per-contour dispatch budgets. A fully automatic provider switch risks moving
conversation history across providers, consuming the wrong contour's quota,
or resetting the current conversation. Text and memory must never be routed
from protected contexts to an external API implicitly.

## Decision

Add an explicit, no-network **Подбор модели** advisor. It consumes only
provider catalog metadata, reported availability, and owner-entered workload,
complexity, expected context/output, and capability. Cloud recommendations
default off. Memory, confidential and networked/lab profiles remain local-only
even if the toggle is requested. The advisor cannot retrieve a draft, archive,
memory cards, key, or service data.

It filters real pinned installed local models and fresh free OpenRouter
catalog rows. Respects the active application's local Ollama context of 4,096
and max output of 512, the route catalog context and client cap of 2,048
output for OpenRouter. Generic text models can attempt to generate code;
the advisor does not imply a measured coding score or reliable execution.
Only catalog-confirmed Tool Calling is recommended for cloud tool proposals.
Image routes are currently unsupported. No metered, unknown-price, duplicate,
unverified-provider or stale routes are offered.

Simple work favors the compact installed local model. Moderate/difficult
local work favors the 4B model on this target Mac; all local requests still
recheck installed weights. Cloud candidates favor the explicitly selected
free model, then openrouter/free, then stable ID. This is a deterministic UI
preference, not benchmark quality ranking. The app budget preflight simulates
a reservation on a value copy; nothing changes on disk during recommendation.
It uses planning estimates, while transport reserves against its exact
serialized payload and output bound. Free pricing is not an assurance of
quota availability or measured usage.

The owner may explicitly choose the fresh recommendation in an **empty**
personal conversation only. A second check re-evaluates the route, privacy,
catalog and budget before using existing provider/model settings. No model
request is sent, and provider selection never grants cloud send permission.
If chat has a draft, history or a temporarily parked chat, selection is disabled; the owner can start
a separate conversation manually. Engineering recommendations inspect the
engineering quota and offer navigation to the existing isolated work pair;
the lane checks its own key/catalog and binds its own engineering authority.
No automatic identity or history transfer between pair and personal chats.

## Consequences

The feature operationalizes provider-independent policy without brittle
automatic switching or unreviewed context movement. A future autonomous
engineering executor may use the same policy with explicit privacy
classification, exact context estimate and per-job owner grants. It must not
treat the advisory preview as a reservation or authorization. The current
Gemini, ChatGPT and local model request meters are not integrated into the
OpenRouter budget authority, and this advisor deliberately excludes them as
cloud destinations unless their own safe verified inventory adapters are
later built. Engineering and personal limits do not partition external
account quotas.

## Verification

Pure advisor/routing/budget tests ran the exact source offline with Swift 6.4.2 (9/9 passed). A separate
native mock-transport inventory test exercises real LocalProvider digest
discovery and OpenRouter free catalog selection without generation. The
macOS integration runner is needed to compile SwiftUI and run that adapter
test. No real API key, personal data or paid operation is used.
