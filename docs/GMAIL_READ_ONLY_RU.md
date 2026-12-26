# Реальный Gmail — ограниченный режим чтения

В разделе **Сервисы → Gmail → Открыть Gmail** можно подключить собственный
OAuth-клиент Google. Это отдельный экспериментальный клиент Gmail API,
не симулятор, не интеграция через Gemini/Codex/ChatGPT и не почтовый бот.

## Первый вход

1. Создать собственный проект в [Google Cloud Console](https://console.cloud.google.com/).
   Включить [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com).
   MAIN не создаёт для пользователя проект, не подключает биллинг и не требует
   платного ИИ или API-ключа Gemini.
2. В Google Auth Platform → Branding/Audience заполнить сведения приложения
   и выбрать применимый тип аудитории. Если используются External/Testing,
   добавить собственный аккаунт в Test users.
   В Data Access выбрать только
   `https://www.googleapis.com/auth/gmail.readonly`.
3. В Google Auth Platform → Clients создать OAuth Client ID типа **Desktop app**.
   Использовать свои значения Client ID и Client secret из консоли (или скачанного
   Desktop JSON). Вводить значения только непосредственно в MAIN;
   не вставлять secret в чат, README, репозиторий или логи.
4. В MAIN открыть реальный Gmail. Указать ID и secret. При необходимости
   отметить «Сохранить локально в Связке ключей», что заменит ранее сохранённое
   подключение данного профиля. Нажать «Войти в Google…».
5. Системный браузер открывает официальный Google OAuth; проверить название
   своего проекта, выбранный аккаунт и запрашиваемое разрешение. Ввести
   пароль/2FA при необходимости только на странице Google. Если Google
   отказывает в доступе, не обходить проверку: смотреть точную причину в
   официальном интерфейсе (Test user, настройка API, политика организации и т. п.).
6. Вернуться в MAIN: после входа автоматически загружаются входящие. Чтобы прочитать отдельное письмо,
   нажать на него. Для ответа можно напечатать локальный черновик и вручную
   скопировать его в Gmail; сетевой отправки или создания Gmail drafts нет.
7. При новом открытии Gmail используется сохранённое подключение автоматически.
   Уже загруженный список текущего сеанса показывается сразу, если ему менее пяти минут; иначе загружается новый. Кнопка «Обновить» остаётся.
   «Отключить на Mac» удаляет локальное подключение; чтобы полностью отозвать
   разрешение Google, пользоваться [управлением подключениями аккаунта](https://myaccount.google.com/connections).

## Ограничения, данные и проверки

- Google относит gmail.readonly к restricted scopes. Свой тестовый проект/аккаунт
  не гарантирует доступ; для распространения могут понадобиться согласование
  Google, проверка и, в зависимости от обработки данных, аудит безопасности.
  Для External/Testing refresh token Gmail обычно истекает через семь дней.
  Тогда нажать «Войти заново» для штатного OAuth с сохранённым Desktop client config. Правила
  Google остаются действительными, обход ограничений не реализован.
- OAuth использует системный браузер, временный IPv4 loopback listener с
  тайм-аутом 180 секунд, случайные state и PKCE S256. Допустим только
  gmail.readonly; более широкий фактически выданный scope отклоняется.
  Token exchange/refresh только по HTTPS к oauth2.googleapis.com.
  Gmail GET только к gmail.googleapis.com, редиректы запрещены. Нет
  фоновых запросов, автоматических повторов, произвольных URL или почтовых
  write-методов.
- При одном обновлении запрашиваются не более 10 результатов INBOX, для каждого
  только отправитель, тема, дата и статус непрочитанного. Дополнительные страницы
  не запрашиваются.
- Предпросмотр получает одно явно выбранное письмо. Один ответ Google ограничен
  1 МБ по фактически прочитанным байтам; при превышении операция прекращается.
  Обычный UTF-8 text/plain декодируется из base64url, до 12 000 символов. HTML
  не рендерится, ссылки/пиксели не загружаются, запросов вложений нет.
  При отсутствии доступного plain text MAIN извлекает инертный текст и абзацы из ограниченного HTML, без WebView, стилей, скриптов, изображений или ссылок. Если извлечение невозможно, показывается короткий snippet от Gmail.
  Полный API-ответ может содержать встроенные MIME-части; вложения и исходный HTML
  не отображаются и не сохраняются. Открывающийся в браузере Gmail остаётся
  основным клиентом для полных писем.
- Ни письмо, ни его метаданные, ни черновик не записываются в базу MAIN,
  не индексируются в личной памяти, не отправляются моделям или на сервер MAIN.
  При закрытии окна очищаются текст письма и черновик; заголовки остаются только в RAM текущего приложения, при повторном открытии используются до пяти минут с момента загрузки. После закрытия приложения или входа в конфиденциальный режим RAM-сессия очищается. Связка ключей
  по явному выбору содержит только Desktop client config + refresh token с
  областью текущего профиля; access token используется временно. Никаких
  паролей Google в MAIN.
- Использование полученной из Google Workspace scopes информации предназначено
  только для явно выбранной пользователем функции чтения и должно соответствовать
  [Google API Services User Data Policy и Limited Use](https://developers.google.com/workspace/workspace-api-user-data-developer-policy).
- Автоматический mock-only тест проверяет построение OAuth запросов,
  валидацию callback и scopes, обмен/обновление токена, ограниченную загрузку
  заголовков, предпросмотр выбранного письма, инертное извлечение HTML без сетевых ресурсов и отказ от вложений и отсутствие
  повтора запроса при отказе. Он не подтверждает реальную авторизацию,
  native Keychain, системный браузер, интерфейс и работу Gmail у конкретного
  пользователя. Для этого нужна отдельная приёмка на Mac с тестовым Google аккаунтом.

## Первичные источники

- [Настройка OAuth consent screen](https://developers.google.com/workspace/guides/configure-oauth-consent)
- [OAuth Desktop, PKCE и loopback](https://developers.google.com/identity/protocols/oauth2/native-app)
- [Сроки refresh token](https://developers.google.com/identity/protocols/oauth2)
- [Области доступа Gmail](https://developers.google.com/workspace/gmail/api/auth/scopes)
- [Верификация restricted scopes](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification)
- [Gmail API messages.list](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list)
- [Gmail API messages.get](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/get)
- [Gmail API формат Message](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages)

Проверки без сети: `python3 scripts/dot_portable_gmail.py` (Linux Swift),
`swift test --filter GmailReaderTests` (macOS).
