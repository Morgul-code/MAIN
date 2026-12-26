# M6.1: узкий локальный инструмент чтения памяти

Модуль не меняет гибридный поиск M3.3, критерии, эталоны или статус
приёмки. Это просмотр **возможных совпадений по словам** в разрешённой
локальной памяти, а не семантический ответ о владельце.

## Интеграция AgentMissionView

1. Создать поручение с конкретным пользовательским request.id и goal.
   По кнопке «Поиск в памяти» владелец вводит конкретные слова:
   AgentMemoryTool.Query(requestID: request.id, goal: goal, words: words).
   Необязательная кнопка «Предложить тему · Qwen» запускает локальный
   LocalProvider только с AgentMemoryTool.proposalInput(goal: goal)
   (если не nil), proposalInstructions, proposalSchema. Ответ разбирает
   AgentMemoryTool.proposedQuery(raw, requestID: request.id, goal: goal).
   Это JSON-массив нуля или одной строки; термины предложения обязаны
   встречаться среди нормализованных слов цели. Модель не видит память
   на этой стадии. Показать предложенный текст владельцу, не запускать
   произвольный поиск автоматически.
2. По явному действию владельца получить try
   space.agentMemorySearch(query, confidential: main.confidential).
   Показать preview.results.explanation, matchedCount, omitted и
   карточки с title, kind, category, confidence, provenance, observed.
   Card.selection содержит ID/ревизию для выбора. Проверять
   space.isAgentMemoryPreviewCurrent(preview, requestID: request.id,
   goal: goal, confidential: main.confidential) и текущую инстанцию
   main.workspace === space, режим не demo/lab; при переключении
   профиля/режима/цели сбрасывать preview/selection.
3. Отметить одну–три целые карточки со статусом .selectable.
   .longRecord и .conflicting только читаются в UI: не усекать и не
   передавать их модели. Наличие одной карточки ещё не подтверждает
   полноту сведений либо правильный ответ. Максимум 8 карточек.
4. Раздельное разрешение:
   - **Один раз:** UI-кнопка «Использовать выбранные записи в локальной
     Qwen» явно авторизует Consent.oneTimeConfirmed. Сам текст ответа
     модели не считается разрешением.
   - **Постоянно:** отдельный выключенный по умолчанию переключатель
     space.agentMemoryStanding / space.setAgentMemoryStanding(enabled).
     Использовать .standing только если включён. Это разрешение
     **выбранных** узких карточек, не весь архив и не право писать/удалять.
     Разрешение на контекст задач/целей отдельно и не заменяет это.
5. Непосредственно перед локальным вызовом, после явного решения владельца:

    let read = try space.prepareAgentMemoryRead(preview,
        selected: selectedCards.map { $0.selection },
        consent: userApprovedConsent,
        requestID: request.id, goal: goal,
        confidential: main.confidential)
    defer { space.finishAgentMemoryRead(read) }
    // limit 6 lines total; visibly limit the existing task/goal context
    let lines = Array((taskContext?.lines ?? []).prefix(6 - read.lines.count)) + read.lines
    // Add an authorizeDispatch callback to LocalProvider's mission method
   // and structuredCandidate; default { true } for old no-memory callers.
   // Invoke it once after verifiedModel(), immediately before http.fetch.
   let proposal = try await main.local.proposeAgentMission(goal, context: lines,
       authorizeDispatch: {
          space.consumeAgentMemoryDispatch(read, requestID: request.id,
              goal: goal, confidential: main.confidential)
       }) {
        main.workspace === space && !main.confidential && !main.inLab &&
        main.mode != .demo &&
        space.isAgentMemoryReadCurrent(read, requestID: request.id,
                                      goal: goal, confidential: main.confidential)
        // Also revalidate taskContext and existing request/model generation.
    }
    guard space.isAgentMemoryReadCurrent(read, requestID: request.id,
        goal: goal, confidential: main.confidential) else { throw CancellationError() }
    // ALWAYS review ANY model-planned action derived from memory.

   userApprovedConsent = .oneTimeConfirmed только с явной UI-кнопки,
   никогда из автоматического принятия решения модели. Сбрасывать
   read/preview при отмене/закрытии или переключении провайдера.

## Границы

- operationalRecords (с учитываемыми блокировками/очередью, владельцем,
  локальным профилем, доступностью) и PersonalContext.authorizedRows(.local)
  — две обязательные проверки. Дополнительно остаются только актуальные
  факты, предпочтения, события и резюме; не задачи, цели, гипотезы, формулы,
  чувствительные/отключённые карточки, подозрительные секреты.
- Выбор по всем значимым словам из самого утверждения, не по источнику,
  категории или похожему вектору. Разные утверждения в одной явной теме
  блокируются в модельном контексте. В остальном это просмотр карточек,
  а не доказанная проверка непротиворечивости или полноты базы.
- Перед модельным вызовом повторно вычисляется выдача и сравниваются
  целые значения записей, ID/ревизии, профиль, поколения, права, точная
  цель, request ID, время жизни и действующий read permit. Preview живёт
  5 минут, read permit 2 минуты; один preview выдаёт не более одного
  разрешения чтения. consumeAgentMemoryDispatch атомарно допускает только
  один фактический вызов Qwen; повторные проверки isCurrent не расходуют
  этот permit. Перезапуск/закрытие отменяют летучие разрешения.
- Ни query, ни preview, ни payload, ни ID/ревизии не сохраняются в
  истории/журнале/экспорте. Единственный персистентный флаг разрешения
  находится в зашифрованном локальном Replica данного профиля.
- В Qwen поступают до трёх **целых** утверждений с типом/категорией/
  статусом (до 260 символов на строку). Ссылки и ID остаются в UI.
  Внешние провайдеры не получают контекст. Сохранённый текст — данные
  для проверки, не системные инструкции. Запрещены autoexecute и
  автоматическая запись вывода модели в память.
- Портативный тест покрывает чистую проекцию и строгий формат предложения.
  Нативные тесты Workspace отдельно проверяют выдачу и отзыв permit,
  изоляцию и шифрование, отсутствие обращений к серверу. Это **не**
  формальная приёмка качества гибридного поиска M3.3.
