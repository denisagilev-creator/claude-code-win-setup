# Провайдеры и совместимость

## Что требуется от endpoint-а

Claude Code говорит на **диалекте Anthropic Messages API**. Адрес, который
указывается в `ANTHROPIC_BASE_URL`, — это корень, к которому добавляется
`/v1/messages`. То есть итоговый запрос уходит на:

    {ANTHROPIC_BASE_URL}/v1/messages

Что endpoint должен уметь:

* `POST /v1/messages` в формате Anthropic Messages API;
* потоковый ответ (SSE) — Claude Code работает в стриминговом режиме;
* блок `tools` и `tool_use`/`tool_result` — иначе не будет работать ни один
  инструмент;
* заголовок `Authorization: Bearer …` **или** `x-api-key: …` (зависит от
  провайдера, выбор делается при установке);
* желательно — поддержка `system`, `thinking` и больших лимитов токенов.

**OpenAI-совместимые endpoint-ы (`/v1/chat/completions`) не подойдут.**
Если провайдер даёт только OpenAI-диалект, нужен адаптер — либо другой
провайдер из списка ниже.

## Каталог моделей

Установщик пробует взять список моделей у endpoint-а: `{base}/v1/models`.
Если каталог доступен, в диалоге показываются реальные модели с размером
контекста, а суффикс `[1m]` и проверка «окно модели ≥ лимита автокомпакта»
решаются автоматически.

Каталог есть у OpenRouter и RouterAI. У DeepSeek Anthropic-эндпоинт каталога
не отдаёт — там установщик использует список из пресета и спрашивает про `[1m]`
сам.

## Пресеты

| # | Провайдер | `ANTHROPIC_BASE_URL` | Модель по умолчанию | Стиль авторизации | `[1m]` по умолчанию |
|---|---|---|---|---|---|
| 1 | DeepSeek | `https://api.deepseek.com/anthropic` | `deepseek-flash` | Bearer | да |
| 2 | OpenRouter | `https://openrouter.ai/api` | `deepseek/deepseek-v4.1-flash` | Bearer | да |
| 3 | RouterAI | `https://routerai.com/api` | `deepseek/deepseek-v4.1-flash` | Bearer | нет |
| 4 | Свой Base URL | спрашивается | `claude-sonnet-4-5` | на выбор | нет |

### DeepSeek

Официальный Anthropic-совместимый эндпоинт. Ключ — в
[api.deepseek.com](https://platform.deepseek.com/api_keys).

Модели: `deepseek-flash` (быстро, дёшево), `deepseek-v4-pro` (сильнее, дороже).

### OpenRouter

Единый шлюз ко многим провайдерам. Ключ — в
[openrouter.ai/keys](https://openrouter.ai/keys). Идентификаторы моделей —
в формате `вендор/модель`, точный список на [openrouter.ai/models](https://openrouter.ai/models).

### RouterAI

Шлюз с оплатой в рублях — удобно, когда карты в рублях не работают.
Ключ и список моделей — на [routerai.com](https://routerai.com).

У пресета base URL задан как `https://routerai.com/api` (по аналогии с
OpenRouter, чтобы итоговый путь был `…/api/v1/messages`). **Установщик
переспрашивает base URL с этим значением по умолчанию** — если у RouterAI
другой адрес Anthropic-эндпоинта, впиши его.

Дефолт `[1m]` выключен: фактическое окно моделей у шлюза лучше проверять
на [routerai.com/models](https://routerai.com/models).

### Свой Base URL

Любой Anthropic-совместимый адрес, включая официальный Anthropic:

    https://api.anthropic.com

Для официального Anthropic ключ выглядит как `sk-ant-…`, аутентификация —
`x-api-key`. Поэтому при выборе «Свой Base URL» по умолчанию предлагается
стиль `x-api-key` — переопредели вопросом или флагом `-AuthStyle x-api-key`.

## Добавить свой пресет

Пресеты лежат в массиве `$script:ProviderCatalog` в начале `install.ps1`.
Скопируй существующий блок, поменяй `Name`, `Slug`, `BaseUrl`, `DefaultModel`,
`KeyHint`, `ModelHint` — и добавь пункт в меню `Select-Provider`.

`Slug` используется как в имени файла (`settings.<slug>.json`), так и в имени
команды запуска (`claude-<slug>`), поэтому он должен быть без пробелов и
кириллицы.
