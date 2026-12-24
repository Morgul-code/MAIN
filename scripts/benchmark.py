"""Reproducible loopback probe. Synthetic, fixed input only. No proxies or redirects."""
import http.client
import json
import subprocess
import threading
import time

MODEL = "qwen3:1.7b"
SCHEMA = {
    "type": "object",
    "properties": {"tasks": {"type": "array", "items": {"type": "string"}}},
    "required": ["tasks"], "additionalProperties": False,
}
CASES = [
    ("dialogue", "У меня 15 минут на подготовку к уроку. Как начать? Дай два коротких шага."),
    ("summary", "Сделай резюме в одном предложении и выдели задачи: встречу перенесли на пятницу. До четверга надо сверить цифры и отправить черновик."),
    ("json", 'Верни JSON с полем tasks. Только задачи, дословно и по порядку, без дат. Текст: Завтра надо купить хлеб и забрать книгу. Встреча прошла вчера.'),
]


def read_memory():
    lines = subprocess.check_output(["ps", "-axo", "rss=,comm="], text=True)
    return sum(int(p[0]) for row in lines.splitlines() if len(p := row.split(None, 1)) == 2
               and p[1].split("/")[-1] in ("ollama", "llama-server")) / 1024


def probe(case, prompt, expected=None):
    payload = {"model": MODEL, "think": False, "stream": True,
               "messages": [{"role": "system", "content": "Отвечай кратко на русском языке."},
                            {"role": "user", "content": prompt}],
               "options": {"seed": 42, "temperature": 0.2, "num_ctx": 4096, "num_predict": 256}}
    if case == "json":
        payload["format"] = SCHEMA
    connection = http.client.HTTPConnection("127.0.0.1", 11438, timeout=90)
    first, output = None, ""
    start = time.monotonic()
    connection.request("POST", "/api/chat", json.dumps(payload).encode(), {"Content-Type": "application/json"})
    response = connection.getresponse()
    assert response.status == 200
    for line in response:
        chunk = json.loads(line)
        delta = chunk["message"]["content"]
        if delta and not first:
            first = time.monotonic() - start
        output += delta
        if chunk["done"]:
            assert chunk["done_reason"] == "stop" and first
            print(case, "ttft %.3f s  total %.3f s  eval %s  RSS %.0f MiB" %
                  (first, time.monotonic() - start, chunk["eval_count"], read_memory()), output, flush=True)
            if case == "json":
                parsed = json.loads(output)
                assert set(parsed) == {"tasks"} and type(parsed["tasks"]) is list
                assert all(isinstance(s, str) for s in parsed["tasks"])
                print("exact match", parsed["tasks"] == (expected or ["купить хлеб", "забрать книгу"]))
            connection.close()
            return
    raise RuntimeError("incomplete stream")


if __name__ == "__main__":
    samples = [read_memory()]
    print("before MiB", samples[0])

    def sample():
        while not finished.wait(.25):
            samples.append(read_memory())

    finished = threading.Event()
    sampler = threading.Thread(target=sample, daemon=True)
    sampler.start()
    try:
        for iteration in range(2):
            for args in CASES:
                probe(*args)
        instructions = ("Верни JSON с полем tasks. Каждая строка начинается с глагола в инфинитиве "
                        "со строчной буквы, затем только дополнение из исходного текста. Убери сроки, "
                        "слова «надо», «нужно», выполненные действия. Сохрани порядок и исходные слова. "
                        'Пример: «В среду надо взять зонт и найти ключи» → ["взять зонт", "найти ключи"]. Текст: ')
        for text, expected in [
            ("Завтра надо купить хлеб и забрать книгу. Встреча прошла вчера.", ["купить хлеб", "забрать книгу"]),
            ("До четверга нужно сверить цифры и отправить черновик.", ["сверить цифры", "отправить черновик"]),
            ("Вчера я купил чай. Сегодня надо вымыть чашку.", ["вымыть чашку"]),
        ]:
            probe("json", instructions + text, expected)
    finally:
        finished.set()
        sampler.join()
        print("peak RSS MiB", max(samples))
