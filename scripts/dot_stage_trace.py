#!/usr/bin/env python3
"""Synthetic-only stage diagnosis. Instrument a disposable Swift copy, never MAIN.app.

The diagnostic logs only stable synthetic fixture row indices. It does not
change ranking decisions, thresholds, permissions or score labels.
"""
from collections import Counter
import json
import re


def instrument_ranker(source):
    def replace_one(before, after):
        nonlocal source
        if source.count(before) != 1:
            raise RuntimeError("trace anchor changed; inspect candidate source")
        source = source.replace(before, after)
    replace_one('        for part in segments {',
                '        let traceRow = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.0.id, $0.offset) })\n'
                '        for (traceClause, part) in segments.enumerated() {')
    replace_one('            var candidates: [Hit] = []\n',
'''            // Synthetic-only observation of the original relevance condition
            // before independent permission/slot filters. No rows added.
            var traceRaw: [Int] = [], tracePrefilter: [Int] = []
            var traceLexical: [(Int, Double)] = []
            for (i, pair) in rows.enumerated() {
                let match = anchors.intersection(index[i].all)
                let vector = dense[pair.0.id] ?? 0
                let dated = target != nil && pair.1.isTask
                let semantic = vector >= bestVector - 0.01 && (vector >= 0.50 || vector >= 0.425 && gap > 0.08)
                if !match.isEmpty || dated || semantic { traceRaw.append(i) }
                if !match.isEmpty {
                    traceLexical.append((i, match.reduce(0.0) { $0 + weights[$1, default: 0] }))
                }
            }
            // An oracle upper bound for a wider candidate union, not an
            // accepted result and not a production change.
            let traceTopLex = traceLexical.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
                .prefix(20).map { $0.0 }
            let traceTopDense = dense.sorted {
                $0.value == $1.value ? traceRow[$0.key, default: -1] < traceRow[$1.key, default: -1] : $0.value > $1.value
            }.prefix(20).compactMap { traceRow[$0.key] }
            var candidates: [Hit] = []
''')
    replace_one('''                let match = anchors.intersection(entry.all)
                let vector = dense[record.id] ?? 0''',
'''                tracePrefilter.append(i)
                let match = anchors.intersection(entry.all)
                let vector = dense[record.id] ?? 0''')
    replace_one('''            guard !candidates.isEmpty || !directFallback.isEmpty else { continue }''',
'''            let traceCandidate = candidates.compactMap { traceRow[$0.record.id] }
            let traceProof = candidates.filter { hit in
                guard let terms = termsByID[hit.record.id] else { return false }
                return proof.permits(terms)
            }.compactMap { traceRow[$0.record.id] }
            let stages: [String: [Int]] = [
                "raw": traceRaw, "prefilter": tracePrefilter, "candidates": traceCandidate,
                "proof": traceProof, "direct_fallback": directFallback.compactMap { traceRow[$0.record.id] },
                "top20": Array(Set(traceTopLex + traceTopDense)).sorted()
            ]
            if let bytes = try? JSONSerialization.data(withJSONObject: stages, options: [.sortedKeys]) {
                print("DOTSTAGE", traceClause, String(decoding: bytes, as: UTF8.self))
            }
            guard !candidates.isEmpty || !directFallback.isEmpty else { continue }''')
    replace_one('''        return (pack(groups), ambiguous, exceedsBudget)''',
'''        let packed = pack(groups)
        let observation: [String: [Int]] = [
            "grouped": Array(Set(groups.flatMap { $0.required + $0.optional }.compactMap { traceRow[$0.record.id] })).sorted(),
            "packed": packed.compactMap { traceRow[$0.record.id] }
        ]
        if let bytes = try? JSONSerialization.data(withJSONObject: observation, options: [.sortedKeys]) {
            print("DOTPACK", String(decoding: bytes, as: UTF8.self))
        }
        return (packed, ambiguous, exceedsBudget)''')
    return source


def stage_report(dataset, output):
    # This runs outside Swift, after all predictions. The input labels are
    # never staged into the instrumented retrieval executable.
    pending = []
    packed = None
    gated = None
    seen = set()
    coverage = Counter()
    losses = Counter()
    detail = []
    groups = {}
    clause_counts = Counter()
    n = len(dataset["cases"])
    for line in output.splitlines():
        if line.startswith("DOTSTAGE "):
            _, clause, payload = line.split(" ", 2)
            if int(clause) != len(pending):
                raise ValueError("noncontiguous clause trace")
            pending.append(json.loads(payload))
        elif line.startswith("DOTPACK "):
            if packed is not None:
                raise ValueError("duplicate pack trace")
            packed = json.loads(line.split(" ", 1)[1])
        elif line.startswith("DOTGATED "):
            gated = int(line.split()[1])
        elif line.startswith("DOTRETRIEVE "):
            m = re.fullmatch(r"DOTRETRIEVE (\d+) (\d+) ([01]) (\[.*\])", line)
            if not m:
                raise ValueError(line)
            i = int(m[1])
            if i in seen or i >= n or (packed is None and gated != i):
                raise ValueError("incomplete or duplicated stage trace")
            seen.add(i)
            actual = set(json.loads(m[4]))
            wanted = set(dataset["cases"][i]["ids"])
            group = set((packed or {}).get("grouped", []))
            pack = set((packed or {}).get("packed", []))
            if gated == i:
                if pending or packed is not None or actual:
                    raise ValueError("gated query emitted candidate or result")
            elif not pending or not actual.issubset(pack) or not pack.issubset(group):
                raise ValueError("invalid packing or missing clause trace")
            for clause in pending:
                if not set(clause["proof"]).issubset(clause["candidates"]):
                    raise ValueError("proof outside candidate set")
            unions = {key: set().union(*(set(clause[key]) for clause in pending))
                      for key in ("raw", "prefilter", "candidates", "proof", "top20")}
            unions["direct_fallback"] = set().union(*(set(clause.get("direct_fallback", [])) for clause in pending))
            unions["raw_and_prefilter"] = set().union(*(set(clause["raw"]) & set(clause["prefilter"])
                                                          for clause in pending))
            if any(not 0 <= j < len(dataset["facts"]) for j in actual | wanted | group | pack |
                   set().union(*unions.values())):
                raise ValueError("invalid row index")
            group_name = dataset["cases"][i].get("group", "unknown")
            profile = groups.setdefault(group_name, Counter())
            clause_counts[f"{group_name}:{len(pending)}"] += 1
            coverage["expected"] += len(wanted)
            profile["expected"] += len(wanted)
            for key, ids in {**unions, "grouped": group, "packed": pack, "final": actual}.items():
                count = len(wanted & ids)
                coverage[key] += count
                profile[key] += count
            for j in sorted(wanted - actual):
                if gated == i:
                    reason = "query_not_eligible"
                elif j in pack:
                    reason = "final_clarification_or_payload"
                elif j in group:
                    reason = "packing"
                elif j in unions["proof"]:
                    reason = "post_proof_ranking"
                elif j in unions["direct_fallback"]:
                    reason = "ambiguous_direct_fallback"
                elif j in unions["candidates"]:
                    reason = "evidence_verification"
                elif j in unions["raw"] and j not in unions["raw_and_prefilter"]:
                    reason = "prefilter"
                elif j in unions["raw"]:
                    reason = "relevance_gate"
                else:
                    reason = "candidate_union"
                losses[reason] += 1
                detail.append({"query": i, "expected_row": j, "stage": reason,
                               "in_top20": j in unions["top20"], "clauses": len(pending)})
            pending, packed, gated = [], None, None
    if len(seen) != n or pending or packed is not None or gated is not None:
        raise ValueError(f"incomplete trace: {len(seen)}/{n}")
    if sum(losses.values()) != coverage["expected"] - coverage["final"]:
        raise ValueError("loss accounting inconsistent")
    return {"queries": n, "coverage": dict(coverage), "groups": groups,
            "clause_counts": dict(clause_counts), "missing_by_stage": dict(losses),
            "missing": detail, "not_independent_acceptance": True}
