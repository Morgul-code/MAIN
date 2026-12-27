# MAIN — ночная разработка 27.12.2026, 08:57 МСК

**Проверенная preview M6.25**: [ee3927183e183323c3bdc57cd394c166203e080a](https://github.com/Morgul-code/MAIN/commit/ee3927183e183323c3bdc57cd394c166203e080a), tree d9fd8e5afded4fd0deb5475b23bc304fe64fb56e. Ветки [dot/validated-preview](https://github.com/Morgul-code/MAIN/tree/dot/validated-preview) и dot/m6-agent указывают на этот SHA. Основная main (82d584c) и прежняя dot/m3-m4-integration (f41b4de) не изменены. Разработка шла в облаке и CI; Mac владельца, его профиль, ключи и модели не трогались. Сборка — preview, а не утверждение о полной готовности автономного второго мозга.

## P0: ядро и OpenRouter

- Новый провайдер OpenAI-compatible, отдельный Keychain профиля, управление ключом, проверка ключа/каталога/квот, сохранение выбора модели, динамический каталог, только подтверждённая нулевая цена, openrouter/free и конкретная бесплатная модель.
- Streaming, ограниченный Tool Calling (одно типизированное предложение, отдельная проверка полномочий локального действия), обработка сбоев, ограничений и несовместимости модели; fallback на локальную с сохранением черновика, без автоматической повторной отправки. Отсутствие подходящего бесплатного маршрута — остановка, не платная модель.
- Отчёт токенов, известная стоимость отдельно от неизвестной, при явно ненулевом usage.cost даже в ошибке — устойчивый блокирующий инцидент. В настройках видны бюджет, следующий шаг, состояние каталога, квота, ошибки.
- Реальный OpenRouter не вызван: ключа ещё нет. Все тесты transport были синтетическими, оплата не производилась.

[Первая настройка](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/M69_OPENROUTER_START.md), [официальная документация](https://openrouter.ai/docs/api_reference/authentication), [каталог](https://openrouter.ai/docs/api_reference/models), [квоты](https://openrouter.ai/docs/api_reference/limits), [free router](https://openrouter.ai/openrouter/free).

## P1: архитектура и управление ресурсами

- Единый AIProvider, общая личность MAIN, точный контекст текущего чата, дата устройства, объяснение доступных инструментов; локальные, Gemini, ChatGPT-регистрация и OpenRouter остаются разными провайдерами. Маршрутизатор учитывает задачу, возможности, доступность, локальную конфиденциальность и стоимость; в новом пустом чате предлагает маршрут, не отправляет сам.
- Раздельные личный/инженерный контуры; защищённый журнал и резервирование OpenRouter до запроса, дневные/месячные ограничения по токенам, запросам, стоимости и модулю. Локальный дневной/месячный агрегат использования провайдеров; для Gemini/ChatGPT это телеметрия, не обещание принудительных денежных лимитов. Инженерное облако по умолчанию выключено. Ограничены шаги, повторные попытки, длина контекста и резерв вывода.
- Observation: нормализованное событие, журнальная очередь, источники, отдельные grants, дедупликация, шифрование, восстановление, CAS при двух экземплярах. Attention: локальные правила важности/срочности, сроков, конфликтов расписания, состояний задач/целей; группирование, подтверждение замеченных событий. Анализ не вызывает модель на каждое событие.
- Контуры наблюдения, внимания, интеллектуального анализа и действия отделены. Никакого скрытого сбора экрана, клавиш или постоянного микрофона.

## P2 и предыдущий backlog

| Запрос | Реализовано | Граница |
|---|---|---|
| Модель действует в MAIN | Обычный локальный агент: задачи, проекты, шаги, точное завершение, название, срок/приоритет, план дня, проверенное обращение к памяти | Только разрешённые типизированные операции; произвольная запись/удаление/внешние действия не включены |
| Контекст диалога | Локальный список и речь о следующем шаге остаются локальными; точная привязка текущей модели/профиля/сессии. История и отдельные пары чатов, черновики и архивы | Не отправляет всю память внешнему API, не переносит скрытые локальные результаты в облачный контекст |
| Интеграции | Локальное чтение разрешённых Gmail, Todoist, календаря; импорт Todoist, проверяемые операции Todoist/Calendar, Gmail черновики и ответы без отправки, Google Drive метаданные, ограниченное чтение публичного GitHub | Реальный аккаунт, OAuth и внешние операции требуют пользовательского подключения/проверки. Gmail send не реализован |
| Импорт памяти | Многопакетный импорт ChatGPT, фильтр, просмотр, правка отдельного факта, категория, дедупликация, явное локальное сохранение | Нет автоматического импорта истории из одного лишь входа в аккаунт, нет полного переноса памяти в Gemini/OpenRouter |
| Интерфейс | Читаемая разметка текста, безопасные таблицы/код, отдельные чаты и копирование, режим следования за прокруткой, свёрнутые диагностики, выделенная панель внимания/бюджетов | Реальный визуальный UX на Mac владельца ещё надо оценить |
| Голос | Фильтрация озвучивания, команды скорости, осмысленное перебивание и возобновление, диагностика доступности локального ресурса русского распознавания, резерв ручного перебивания | Живой микрофон, акустическое эхо и точность разговорной речи не подтверждены |
| Инженерный агент | Отдельный бюджет, защищённые задачи/чекпоинты, выбор каталога, безопасный read-only просмотр файлов, детерминированные JSON/текстовые проверки, локальная консультация, просмотр diff, явное создание нового .md/.txt и экспорт нового .patch | Не выполняет shell, не применяет patch и не перезаписывает исходники автоматически; GitHub запись не реализована |
| Наблюдатели | Локальные задачи/план, учёба/оценки, цели, тренировки, ручной таймер, метаданные сохранённых локальных диалогов, ручные даты телефона/финансов, просмотренные кэши Gmail/Calendar/Todoist, ручной публичный GitHub | Нет фоновой сетевой синхронизации, наблюдения за чужими приложениями, LMS, мобильного/банковского подключения. Автообработка лишь уже вручную полученного кэша с действующим разрешением |
| Изображения | Локальный MFLUX preview и отдельный эксперимент Cloudflare FLUX с явным согласованием | Не скачаны веса, не выполнены реальные запросы, качество не проверено. Бесплатность Cloudflare не обещается без подходящего тарифа |
| VPN | Поддержка ранее предусмотренного локального прокси Gemini | Встроенный VPN и обход региональных ограничений не реализованы |

## Проверки

- [Нативный macOS Actions run 52063165718](https://github.com/Morgul-code/MAIN/actions/runs/52063165718), job 160980661062: **879 Core / 93 App = 972 теста, 962 прошли, 10 условно пропущены**, release bundle и проверка локальной подписи, privacy, синтетический перезапуск, ACTION_LIFECYCLE, APPOINTMENT_LIFECYCLE прошли. Исправлен воспроизводимый сбой локального продолжения списка задач при OpenRouter (точный UUID сессии проверен, смена ключа аннулирует контекст). Сборка CI подписана временной локальной подписью; для сохранения вашей подписи сборка на своём Mac, не скачивание произвольного CI app.
- Exact portable: 42 офлайн скрипта, 547 тестовых исполнений (есть пересечения), 0 ошибок; Swift parse, privacy, git diff pass. Это не 547 уникальных нативных тестов и не реальная облачная генерация.
- Реальное распознавание русского на предыдущем облачном Mac: Milena синтез успешен, PCM и progressive local words не прошли из-за отсутствия/недоступности языка/формата. M6.22 добавил диагностику причины; реальный микрофон не включался.
- М3.3 не принята: знакомые 178/178 регрессионных вопросов прошли с реальным EmbeddingGemma, историческая полнота 79/90, но два независимых новых синтетических набора провалили общие пороги. [A](https://github.com/Morgul-code/MAIN/blob/dot/m619-blind-result/docs/DOT_M619_BLIND_A_RESULT.md): recall 72,73%, overall precision 84,85%, correct empty 61,54%; [B](https://github.com/Morgul-code/MAIN/blob/dot/m621-blind-result/docs/DOT_M621_BLIND_B_RESULT.md): recall 71,25%, overall precision 81,43%, correct empty 71,88%; positive precision соответственно 98,25% и 93,44%. Авторы и рецензенты независимые агенты, не внешние люди. Порог 90/85/90 не достигнут. Оба корпуса были заморожены до предсказаний; не подстраивать под них правила. Следующий шаг — структурировать утверждение и тип связи, проверять каждый слот отдельно и провести новый blind тест. Не выдавать preview за надёжную память всего профиля.

## Как обновиться

Закрыть MAIN. Сохранить прежнюю папку ~/Desktop/M.A.I.N, .local, подпись, профиль. Если git status --short не пуст, не сбрасывать изменения.

```bash
(
set -e
cd ~/Desktop/M.A.I.N
if [ -n "$(git status --porcelain)" ]; then echo "Есть локальные изменения"; exit 1; fi
git fetch origin refs/heads/dot/validated-preview:refs/remotes/origin/dot/validated-preview
if git show-ref --verify --quiet refs/heads/dot/validated-preview; then
  git switch dot/validated-preview
  git merge --ff-only origin/dot/validated-preview
else
  git switch -c dot/validated-preview --track origin/dot/validated-preview
fi
XCODE_APP=$(find /Applications -maxdepth 1 -name 'Xcode*.app' | head -n 1)
export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
unset SDKROOT TOOLCHAINS
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
xcodebuild -version && scripts/build.sh && open MAIN.app
)
```

Первый тест: OpenRouter → [получить ключ](https://openrouter.ai/keys) → ввести только в окно MAIN → Сохранить на Mac → Проверить подключение, каталог и квоту → openrouter/free или подтверждённая бесплатная модель → «Объясни замыкания на вымышленном примере». Не пополнять баланс. Если нет бесплатного маршрута, не переключаться на платный. Перезапустить, проверить ключ/выбор и заново обновить каталог. Затем «Покажи задачи» → «Из чего бы ты предложил начать» (локально, без отправки списка), обычный нейтральный вопрос, тест одного синтетического действия. Для последующих обновлений есть scripts/update-preview.sh --stable.

## ADR

- [OpenRouter](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_OPENROUTER_PROVIDER.md), [vault/UI](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_OPENROUTER_VAULT_UI.md), [сохранённая модель](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_OPENROUTER_SAVED_MODEL_PREFERENCE.md), [контекст](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M613_OPENROUTER_CONTEXT.md), [обработка ненулевой стоимости](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M622_OPENROUTER_BILLING_EVIDENCE.md).
- [Routing/budget](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M69_MODEL_ROUTING_BUDGET.md), [module budgets](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M615_MODULE_BUDGETS.md), [durable usage](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M620_DURABLE_PROVIDER_USAGE.md).
- [Observation/Attention](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M69_OBSERVATION_ATTENTION.md), [concurrency](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/DOT_M616_OBSERVATION_CONCURRENCY.md), [foreground cache](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M620_FOREGROUND_CACHE.md), [reviewed context](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M616_REVIEWED_CONTEXT.md).
- [Engineering](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_ENGINEERING_JOB_FOUNDATION.md), [read inspector](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_ENGINEERING_READ_INSPECTOR.md), [patch export](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M623_PATCH_HANDOFF.md), [session binding](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ADR_M625_PROVIDER_SESSION_BINDING.md).
- [Карта этапов](https://github.com/Morgul-code/MAIN/blob/dot/validated-preview/docs/ROADMAP_CURRENT.md).

## Коммиты основной линии независимой ветки

- `ee39271` M6.25: bind local task navigation to one explicit provider session
- `9733dfd` M6.24: distinguish unknown cost from explicitly reported zero
- `b438f1d` M6.23: verified independent patch export, workspace scope checks and updated roadmap
- `195125c` M6.23: improve bounded voluntary manual activity session (no system observation)
- `111f4eb` Show local budget block in OpenRouter setup
- `5fc5fc2` M6.22: tighten free-only billing incidents and local voice resource diagnostics
- `8bc391f` Carry native test macro correction into M6.21 integrated candidate
- `305661c` Retain no-task assertion while avoiding Swift Testing optional-chain macro bug
- `dca0310` Fix SwiftUI optional preview and shadowed error state in M6.20
- `9a1afdf` M6.20: reviewed deadline action, foreground cache observation and durable provider usage
- `1eb1df0` M6.20: owner-correctable memory import preview and explicit current-profile guard
- `e1bf8df` M6.19: shared MAIN runtime persona, current date, truthful capability boundaries
- `0001ac2` M6.19: grouped attention, manual metadata import and reviewed new document creation
- `12d7394` Document validated M6.18 checkpoint and safe first-run acceptance
- `e2a45c1` Simplify OpenRouter first-run guidance and collapse detailed diagnostics
- `2dc146c` Return the engineering inspector fallback error message
- `19c4737` Fix MainActor isolation for attention refresh navigation guard
- `0c5630b` Preview updater: install only exact current validated checkpoint by default
- `a250cb9` M6.18: opt-in local dialogue metadata observer with exact grant and profile revision
- `d4c5d45` M6.17: atomic observation journal and exact encrypted profile revision under one lock
- `a51b97f` M6.16: explicit one-shot reviewed context with exact model identity and restricted memory grant
- `9e717a0` M6.15: module budgets, observation, readable chat, bounded engineering workflow and concurrency hardening
- `bc43486` m614 native macOS synthetic directory fixture alignment
- `ee4e998` m613 native macOS synthetic directory fixture alignment
- `0263bd4` Fix macOS engineering test fixture root and explicit directory URL handling without relaxing path guards
- `4406b29` Fix native SwiftUI metadata list scroll in engineering inspector
- `eb39a7d` M6.12: exact task controls, independent encrypted chats, foreground observation, scoped source inspection and usage telemetry
- `efe14f0` M6.11: OpenRouter quota diagnostics, routing advisor, safe observation and engineering workspace
- `960c908` M6.10: separate model budgets, OpenRouter work pair and local attention foundation
- `dee5f4d` M6.9 P0: integrate free-only OpenRouter provider, Keychain, chat, bounded tools and local fallback
- `8fd7b95` M6.8: exact cloud proposals for task rename and project step creation/completion
- `0e60cbf` Test actual daily read-only malicious proposal and fail-closed empty snapshot; repair portable planner fixture
- `5072c2f` M6.7: allow exact owner-reviewed task completion proposal by selected cloud model
- `2ca195a` M6.6: complete exact local project steps from ordinary agent chat
- `bce4c7d` M6.5: combine authorized daily task and calendar context in one local agent turn
- `46972ee` Fix native voice foreground guard and manual interruption regression
- `61afc41` M6.4: existing task/project agent edits, selected cloud proposals, Gmail drafts, encrypted dual chats and cloud FLUX preview
- `36ef615` Fix macOS Swift 6.4 actor-isolated agent scope closure
- `b3bda1e` M6.3: agent service reads with standing local-analysis consent, typed external writes and Drive metadata connector
- `03450b0` M6.2: conversational local agent loop, speech-aware barge-in recovery, Cloudflare GPT-OSS preview
- `c1c5732` M6.1: add bounded agent memory, connected service reads, selected-model planning and local image preview
- `d0b6eca` M6.0: bounded agent tools, project and task execution, local context and capability awareness

Ни одного платного запроса, ключа или реальных личных данных в разработке. Это не финальная приёмка M3.3, облачного аккаунта, живого голоса или автономных внешних операций.
