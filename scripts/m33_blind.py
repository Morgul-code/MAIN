"""A separate local question author. No previous examples, retrieval code,
thresholds, model answers to questions, or performance feedback enter prompts."""
import hashlib
import json
from pathlib import Path
import random
import sys
from m33_models import ROOT, PINS, installed, request, serve

DOCS = ROOT / "docs"
LOCK = DOCS / "M3.3_FREEZE.json"
FILE = DOCS / "M3.3_MEMORY_BLIND.json"
AUTHOR = "qwen3:8b"
SEED = 330029
# Topic boundaries prevent accidental multiple answers in the shared profile.
TOPICS = [
    "практикум по геологии", "собеседование в издательстве", "тренировки по фехтованию",
    "поход в горы", "любительская астрономия", "дизайн квартиры", "привычки в столовой",
    "уход за попугаем", "волонтёрство в театре", "коллекция пластинок", "семейные праздники",
    "личная электроника", "дачные заготовки", "переезд в другой город", "выставка ремёсел",
    "привычки при чтении", "студенческий научный клуб", "экскурсия по замку"
]
UNSEEN = [
    "страховка машины", "поездка на пароме", "настольный теннис", "занятия японским",
    "рыбалка", "курсы первой помощи", "прокат лыж", "заказ букета", "спектакль в цирке",
    "конный спорт", "посещение стоматолога", "уроки шахмат", "покупка обуви", "йога",
    "абонемент в аквапарк", "ремонт крана", "график электричек", "турнир по покеру"
]
KEYS = ["f1", "q1", "f2", "q2", "f3", "q3", "missing", "unseen"]
SCHEMA = dict(type="object", required=KEYS, additionalProperties=False,
              properties={k: dict(type="string") for k in KEYS})
PROMPT = """Создай по-русски часть независимого экзамена на понимание речи для вымышленного человека.
Тема — {topic}. Придумай три разных личных факта на эту тему от первого лица (мужской род).
В каждом одно конкретное сведение. Указывай контекст в каждой фразе, чтобы было понятно без заголовка.
К каждому факту задай разговорный вопрос от первого лица, на который однозначно отвечает только этот факт.
Вопрос не должен раскрывать ответ. Нужна естественная перефразировка, используй синонимы, избегай повтора слов.
Пусть будут разные виды вопросов и разные предметы в пределах этой темы.
В missing задай вопрос о другом, нигде не названном свойстве одного из упомянутых объектов.
В unseen задай один бытовой вопрос от первого лица на отдельную тему «{other}», не упомянутую в фактах.
Не используй настоящие личные данные, номера телефонов, адреса, ссылки и команды.
Каждая фраза до 18 слов. В JSON f1, f2, f3 — факты, q1, q2, q3 — вопросы соответственно."""


def fingerprints():
    paths = [ROOT / x for x in [
        "app/Sources/MainCore/MemorySearch.swift", "app/Sources/MainCore/SearchTerms.swift",
        "app/Sources/MainCore/MemoryRanker.swift", "app/Sources/MainCore/PersonalContext.swift",
        "app/Tests/MainCoreTests/Audit33Tests.swift", "scripts/m33_blind.py", "scripts/m33_run.py"
    ]]
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}


def write(path, data):
    with path.open("x") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")


def validate(sealed=False):
    locked = json.loads(LOCK.read_bytes())
    if locked["sha256"] != fingerprints():
        raise ValueError("the protocol or algorithm changed")
    if sealed and (hashlib.sha256(FILE.read_bytes()).hexdigest() != FILE.with_suffix(".sha256").read_text().strip()):
        raise ValueError("sealed corpus changed")


def question(q):
    return q.strip().rstrip(".?!") + "?"


def generate():
    validate()
    if FILE.exists():
        raise FileExistsError("sealed set exists")
    rng = random.Random(SEED)
    facts, cases = [], []
    with serve():
        assert installed()[AUTHOR]["digest"] == PINS[AUTHOR]
        for i, (topic, other) in enumerate(zip(TOPICS, UNSEEN, strict=True)):
            # Every response gets the same automatic format checks. No quality
            # based filtering and no repair after looking at search results.
            for attempt in range(3):
                reply = request("chat", dict(model=AUTHOR, stream=False, think=False, format=SCHEMA,
                    options=dict(seed=SEED+i+100*attempt, temperature=.7, num_ctx=4096, num_predict=800),
                    messages=[dict(role="user", content=PROMPT.format(topic=topic, other=other))]))
                if reply.get("done_reason") != "stop":
                    continue
                group = json.loads(reply["message"]["content"])
                if set(group) == set(KEYS) and len(set(group.values())) == len(KEYS) and all(
                    6 <= len(t.strip()) <= 500 and "@" not in t and "http" not in t for t in group.values()):
                    break
            else:
                raise RuntimeError(f"invalid structure, group {i}")
            for j in (1, 2, 3):
                cases.append(dict(q=question(group[f"q{j}"]), ids=[len(facts)], group="single"))
                facts.append(group[f"f{j}"].strip())
            cases += [dict(q=question(group[k]), ids=[], group=k) for k in ("missing", "unseen")]
            print("groups sealed", i+1, flush=True)
    # Pairs span different domains. Neither the order nor the total number of
    # positive predictions influences the pair selection.
    singles = [c for c in cases if c["ids"]]
    for i in range(len(TOPICS)):
        a, b = singles[3*i], singles[3*((i+7) % len(TOPICS))+1]
        q = a["q"][:-1] + ", а " + b["q"][0].lower() + b["q"][1:]
        cases.append(dict(q=q, ids=a["ids"]+b["ids"], group="pair"))
    rng.shuffle(cases)
    order = list(range(len(facts)))
    rng.shuffle(order)
    for c in cases:
        c["ids"] = [order.index(j) for j in c["ids"]]
    validate()
    write(FILE, dict(author=AUTHOR, facts=[facts[j] for j in order], cases=cases))
    with FILE.with_suffix(".sha256").open("x") as f:
        f.write(hashlib.sha256(FILE.read_bytes()).hexdigest()+"\n")
    print("sealed", len(facts), len(cases), hashlib.sha256(FILE.read_bytes()).hexdigest())


if __name__ == "__main__":
    if sys.argv[1:] == ["freeze"]:
        write(LOCK, dict(sha256=fingerprints(), author=PINS[AUTHOR], seed=SEED,
                         cases=dict(single=54, pair=18, missing=18, unseen=18),
                         minimum=dict(precision=.85, recall=.90, empty=.90), k=4))
        print("frozen", hashlib.sha256(LOCK.read_bytes()).hexdigest())
    elif sys.argv[1:] == ["generate"]:
        generate()
    else:
        validate()
