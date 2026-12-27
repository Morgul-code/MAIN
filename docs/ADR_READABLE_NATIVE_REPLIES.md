# ADR — Bounded native reply tables and exact code copy

The original stored reply and full-message/full-chat copy are unchanged. Display-only parsing renders simple rectangular Markdown pipe tables with native selectable cells, a header, per-column alignment, wrapping and horizontal scrolling. Escaped pipes and matching inline backticks are handled locally. A malformed table stays literal as one complete block, preserving its original delimiters and line endings. Limits: 10 columns, 48 body rows, 1,200 UTF-8 bytes per cell, 24,000 bytes per table, 1,200 rendered table cells overall, 240 blocks, 1,200 source lines and 120,000 source bytes. Limit overflow falls back to literal text rather than partial reconstruction or a vast view tree.

Each closed code fence has a separate exact clipboard payload: the original interior with indentation, tabs, line endings and trailing newlines, excluding the opening/closing fence markers. Copy writes only to the local clipboard; no execution or outbound communication is attached. Unclosed/invalid fences remain literal.

Supported simple TeX renders known symbols, numeric indices/exponents, standalone fractions and unambiguous nonnested square roots/fractions. Unknown/complex TeX, escaped delimiters, inline code and currency are preserved. No HTML parser, web view, external equation engine, interactive links, remote image loading or script evaluation is introduced.

Gmail offers an optional, initially off local-formatting toggle on the existing sanitized plain-text preview only. The raw-preview copy button always uses the same original sanitized text. No changes to authentication, fetching, sanitization, external requests or mail operations.

Portable tests exercise the production parser and clipboard adapter with an injected synthetic sink, and native tests compile that same adapter without touching the actual clipboard. Native visual review remains separate.
