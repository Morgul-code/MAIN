# MAIN: проверенная preview M6.18

**27 декабря 2026, 05:30 МСК.** Это контрольная точка ночной разработки,
а не заявление о готовности всех автономных функций или реального облака.

## Проверенное состояние

- Коммит: [2dc146c26706add072e825ff03ada7917b0c0c39](https://github.com/Morgul-code/MAIN/commit/2dc146c26706add072e825ff03ada7917b0c0c39).
- [Нативная проверка macOS](https://github.com/Morgul-code/MAIN/actions/runs/52041387570).
- 835 тестов MainCore и 91 тест MainApp, в сумме 926; 916 прошли,
  10 условно пропущены: реальные модели, старые миграционные фикстуры,
  синтетические файлы/каталог/голос при недоступном runtime.
- Release bundle и локальная подпись, синтетический перезапуск,
  ACTION_LIFECYCLE и APPOINTMENT_LIFECYCLE прошли.
- Предыдущий независимый переносимый прогон M6.18: 41 скрипт,
  505 выполнений тестов (есть пересечения), 0 ошибок; нативная проверка
  включает последующие две компиляционные правки.
- Реальные ключи, платные запросы и личные данные не использовались.

## Получение проверенной сборки на Mac

Закройте MAIN. Работайте в прежнем основном каталоге; не удаляйте
существующий профиль, `.local` или локальную подпись. Перед командами
убедитесь, что `git status --short` пуст. Если он не пуст, не сбрасывайте
изменения.

```bash
(
set -e
cd ~/Desktop/M.A.I.N
if [ -n "$(git status --porcelain)" ]; then
  echo "Есть локальные изменения. Обновление остановлено."; exit 1
fi
git fetch origin refs/heads/dot/validated-preview:refs/remotes/origin/dot/validated-preview
if git show-ref --verify --quiet refs/heads/dot/validated-preview; then
  git switch dot/validated-preview && git merge --ff-only origin/dot/validated-preview
else
  git switch -c dot/validated-preview --track origin/dot/validated-preview
fi
)
```

Используйте установленный полный Xcode (если несколько, выберите нужный;
на машине разработчика ранее был Xcode 27.2). Сначала проверьте фактический путь.

```bash
XCODE_APP=$(find /Applications -maxdepth 1 -name 'Xcode*.app' | head -n 1)
export DEVELOPER_DIR="$XCODE_APP/Contents/Developer"
unset SDKROOT TOOLCHAINS
export PATH="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain/usr/bin:$PATH"
xcodebuild -version && scripts/build.sh && open MAIN.app
```

После первичной установки доступен `scripts/update-preview.sh --stable`,
который обновляет только на текущую проверенную ветку. Не запускайте
`--latest` без намерения тестировать непроверенный код.

## OpenRouter: первая безопасная проверка

[Официальные ключи](https://openrouter.ai/keys) · [Инструкция MAIN](M69_OPENROUTER_START.md).

1. Создать собственный ключ, не покупать кредиты ради теста.
2. Выбрать OpenRouter, вставить ключ и сохранить локально.
3. Проверить подключение и актуальный каталог; выбрать `openrouter/free`
   либо конкретную проверенную бесплатную модель.
4. Отправить нейтральное сообщение: «Объясни замыкания на вымышленном примере».
5. Проверить ответ, выбранную модель, счётчик токенов, затем снова открыть
   приложение и убедиться, что выбор и ключ сохранились.
6. При отсутствии маршрута или квоты платный не выбирается. Если ответ ещё
   не начался, черновик может остаться в локальной модели, без повторной
   отправки. Локальный runtime и веса должны уже существовать.

## Архитектурные решения

- [OpenRouter и API-контракт](ADR_OPENROUTER_PROVIDER.md);
  [Keychain и интерфейс](ADR_OPENROUTER_VAULT_UI.md);
  [сохранённый выбор](ADR_OPENROUTER_SAVED_MODEL_PREFERENCE.md);
  [адаптивный контекст](ADR_M613_OPENROUTER_CONTEXT.md).
- [Маршрутизация и бюджеты](ADR_M69_MODEL_ROUTING_BUDGET.md);
  [раздельные бюджеты модулей](ADR_M615_MODULE_BUDGETS.md);
  [аудит конкурентной записи](DOT_M615_BUDGET_CONCURRENCY_AUDIT.md).
- [Observation/Attention](ADR_M69_OBSERVATION_ATTENTION.md);
  [проверка конкурентной записи](DOT_M616_OBSERVATION_CONCURRENCY.md);
  [наблюдение за локальными диалогами](ADR_M616_LOCAL_DIALOGUE_OBSERVATION.md).
- [Ограниченный инженерный контур](ADR_ENGINEERING_JOB_FOUNDATION.md);
  [безопасный проектный просмотр](ADR_ENGINEERING_READ_INSPECTOR.md);
  [предпросмотр diff](ADR_ENGINEERING_PATCH_PREVIEW.md);
  [локальные консультации](ADR_ENGINEERING_ADVISORY_WORKFLOW.md).
- [Минимальный проверенный облачный контекст](ADR_M616_REVIEWED_CONTEXT.md).
  Нет автоматической передачи всей памяти. Сохранённые факты в Gemini
  и OpenRouter не передаются, для ChatGPT требуется точная действующая
  аудитория и одноразовый просмотр.

## Что до сих пор не проверено / не реализовано

Независимая M3.3 приёмка поиска памяти, реальный ключ OpenRouter,
живой микрофон и эхо, реальные интеграции и двухустройственный сценарий
не проверены. Нет скрытой записи экрана, клавиатуры или постоянного микрофона.
Нет произвольного выполнения shell, автозамены исходников или отправки
писем / внешних действий без полномочий. Реальные файлы доступны только
в выбранной безопасной области с ограниченным чтением. Инженерный анализ
пока помощник, а не неограниченный самостоятельный разработчик.
Мобильные и финансовые реальные подключения отсутствуют.

[Полная карта функций и этапов](ROADMAP_CURRENT.md).
