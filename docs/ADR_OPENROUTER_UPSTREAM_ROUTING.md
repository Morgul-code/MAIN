# M6.28: диагностика перегруженного бесплатного пула

Владелец воспроизвёл HTTP 429 вне MAIN при одном бесплатном запросе и остатке 49/50. Точная машинная причина: `limit_source=upstream_provider_shared_pool`, `provider_error_code=overloaded`, `Retry-After=5`. Ни ключи, ни идентификаторы, ни cookies, ни исходное тело ошибки не сохраняются.

В streaming HTTP 429 от фиксированного URL OpenRouter, non-stream 429 и SSE error с числовым code 429 читается только ограниченное типизированное подмножество метаданных. Различаются upstream, capacity, new account, unknown; задержка только ограниченное целое. Никаких внешних текстов и ссылок в UI. Блокировка при положительном usage.cost остаётся приоритетной в SSE/nonstream. Запрос автоматически не повторяется.

[Provider routing](https://openrouter.ai/docs/guides/routing/provider-selection) поддерживает `allow_fallbacks` в рамках модели и `max_price` для фильтрации стоимости. Отдельная opt-in настройка на текущий сеанс позволяет серверу подобрать резервный поставщик **той же конкретной модели**. По умолчанию выключена, сбрасывается при смене ключа, не действует для `openrouter/free`. Цена prompt/completion/request = 0, require_parameters и data_collection deny неизменны, модели в fallback array отсутствуют. Нет обещания, что резервный бесплатный поставщик существует, нет дополнительных клиентских попыток и нет платных запросов.
