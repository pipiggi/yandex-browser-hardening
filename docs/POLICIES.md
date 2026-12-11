# Список политик

Файл сгенерирован из `config/policies.json`. Группы включаются и выключаются в `config/settings.json` → `PolicyGroups`.

Источник значения: **док. Яндекса** — сверено с документацией Яндекс Браузера для организаций; **список Яндекса** — политика есть в официальном списке, значение выведено из названия; **Chromium** — стандартная политика Chromium, Яндекс может её игнорировать. **Домен** — на Windows вне домена/MDM браузер её не применит (см. [справку](../HELP.md)).

## Телеметрия (`telemetry`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `StatisticsReporting` | `0` | Запрет отправки статистики использования в Яндекс | док. Яндекса | да |
| `CrashesReporting` | `0` | Запрет отправки отчётов о сбоях в Яндекс | док. Яндекса | да |
| `YandexUserFeedbackMode` | `0` | Отключить встроенную форму обратной связи с диагностическими данными и снимком экрана | док. Яндекса |  |
| `SafeBrowsingExtendedReportingEnabled` | `0` | Запрет расширенных отчётов о безопасности | док. Яндекса |  |
| `MetricsReportingEnabled` | `0` | Запрет метрик Chromium | Chromium |  |
| `UrlKeyedAnonymizedDataCollectionEnabled` | `0` | Запрет сбора посещённых URL для «анонимной» аналитики | Chromium |  |
| `CloudReportingEnabled` | `0` | Запрет облачной отчётности о браузере | список Яндекса |  |
| `ChromeVariations` | `1` | Эксперименты (variations): только критические исправления | док. Яндекса |  |
| `DomainReliabilityAllowed` | `0` | Запрет отчётов о сетевых ошибках | Chromium |  |
| `WebRtcEventLogCollectionAllowed` | `0` | Запрет сбора логов WebRTC | Chromium |  |
| `UserFeedbackAllowed` | `0` | Запрет отправки отзывов с данными страницы | Chromium |  |
| `RefererEnabledOnFaviconRequests` | `0` | Не передавать Referer при запросе фавиконок | список Яндекса |  |

## Алиса и нейросети (`yandex-ai`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `YandexAliceAIDisable` | `1` | Отключить функции Алисы AI во всех профилях (браузер 26.10.3+) | док. Яндекса |  |
| `YandexAliceMsgDisable` | `1` | Отключить голосовую активацию Алисы и кнопки «Спросить Алису» | док. Яндекса |  |
| `NeuroNtpTools` | `0` | Убрать нейро-инструменты с новой вкладки и из меню | док. Яндекса |  |
| `NeuroQuestionEnabled` | `0` | Кнопка «Спросить Алису AI» в Умной строке (устаревшая политика) | док. Яндекса |  |
| `YandexEnableNeuroSearch` | `0` | Нейро в поисковой строке новой вкладки (устаревшая политика) | док. Яндекса |  |
| `YandexSummarizationDisable` | `1` | Скрыть кнопку пересказа страниц (страница уходит в облако) | док. Яндекса |  |
| `YandexVideoSummarization` | `0` | Пересказ видео | список Яндекса |  |
| `YandexNeuroEdit` | `0` | Нейроредактор выделенного текста (текст уходит в облако) | список Яндекса |  |
| `NeuroDocumentTranslate` | `0` | Нейроперевод документов | список Яндекса |  |
| `YandexImageDescriberButtonEnabled` | `0` | Кнопка описания изображений нейросетью | список Яндекса |  |

## Сервисы Яндекса (`yandex-services`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `YandexShowWebReviews` | `0` | Отзывы о сайтах на панели Protect | док. Яндекса |  |
| `YandexEcomEnabled` | `0` | Кешбэк и промокоды | док. Яндекса |  |
| `InstaserpDisabled` | `1` | Скрыть контекстное меню при выделении текста | док. Яндекса |  |
| `CloudDocumentsDisabled` | `1` | Не открывать офисные файлы через Яндекс Диск | список Яндекса |  |
| `TranslateEnabled` | `0` | Автоперевод страниц (текст страницы уходит в облако) | список Яндекса |  |
| `YandexCloudLanguageDetectEnabled` | `0` | Облачное определение языка страницы | список Яндекса |  |
| `YandexTranslateSelected` | `0` | Перевод выделенного текста | список Яндекса |  |
| `YandexTranslateCursor` | `0` | Перевод по наведению курсора | список Яндекса |  |
| `WordTranslatorDisabled` | `1` | Переводчик слов | список Яндекса |  |
| `YandexTranslateVideosButton` | `0` | Кнопка перевода видео | список Яндекса |  |
| `YandexTranslateImagesButton` | `0` | Кнопка перевода картинок | список Яндекса |  |
| `YandexSubtitlesButton` | `0` | Кнопка субтитров к видео | список Яндекса |  |
| `YandexTextToSpeechButton` | `0` | Кнопка озвучивания текста | список Яндекса |  |
| `YandexSearchImagesButton` | `0` | Кнопка поиска по картинке | список Яндекса |  |
| `EnableSearchByImageInSystemMenu` | `0` | Поиск по картинке в системном меню | список Яндекса |  |
| `YandexSmartCameraDisable` | `1` | Умная камера | список Яндекса |  |
| `NtpNotificationsDisable` | `1` | Уведомления на новой вкладке | список Яндекса |  |

## Яндекс ID (`yandex-id`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `YandexDisableID` | `1` | Отключить Яндекс ID в браузере: профиль, синхронизация, Yandex Pay (включает в себя SyncDisabled) | док. Яндекса |  |

## Синхронизация (если yandex-id выключена) (`sync-only`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `SyncDisabled` | `1` | Запрет синхронизации. Применяется, только если группа yandex-id выключена (Яндекс просит не включать их вместе) | док. Яндекса |  |

## Protect: онлайн-проверки (`protect-lookups`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `YandexDisableSafeBrowsingLookup` | `1` | Запрет онлайн-проверок подозрительных ссылок на серверах Яндекса (локальные списки угроз остаются) | док. Яндекса | да |
| `YandexPhishingProtection` | `0` | Антифишинг банковских карт (отправляет адрес страницы оплаты и первые цифры карты) | док. Яндекса |  |
| `SafeBrowsingProtectionLevel` | `1` | Стандартная защита по локальным спискам (без расширенного режима) | список Яндекса |  |

## Приватность Chromium (`chromium-privacy`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `BlockThirdPartyCookies` | `1` | Блокировать сторонние cookie | список Яндекса |  |
| `SearchSuggestEnabled` | `0` | Подсказки в Умной строке (набираемый текст, история и закладки уходят в поиск) | список Яндекса |  |
| `NetworkPredictionOptions` | `2` | Запрет предзагрузки страниц и ссылок | список Яндекса |  |
| `AlternateErrorPagesEnabled` | `0` | Не отправлять неоткрывшиеся адреса для подсказки исправлений | список Яндекса |  |
| `SpellCheckServiceEnabled` | `0` | Облачная проверка орфографии | список Яндекса |  |
| `AutofillCreditCardEnabled` | `0` | Не хранить банковские карты в браузере | список Яндекса |  |
| `PrivacySandboxAdTopicsEnabled` | `0` | Privacy Sandbox: темы для рекламы | Chromium |  |
| `PrivacySandboxSiteEnabledAdsEnabled` | `0` | Privacy Sandbox: реклама, предлагаемая сайтами | Chromium |  |
| `PrivacySandboxAdMeasurementEnabled` | `0` | Privacy Sandbox: измерение эффективности рекламы | Chromium |  |
| `PrivacySandboxPromptEnabled` | `0` | Privacy Sandbox: не показывать запрос согласия | Chromium |  |
| `PaymentMethodQueryEnabled` | `0` | Сайтам нельзя узнавать, есть ли сохранённые способы оплаты | Chromium |  |
| `ShoppingListEnabled` | `0` | Отслеживание цен | Chromium |  |
| `PromotionsEnabled` | `0` | Промо-контент | Chromium |  |
| `BrowserNetworkTimeQueriesEnabled` | `0` | Запросы точного времени к серверу производителя | список Яндекса |  |

## Сеть (`network`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `WebRtcIPHandling` | `default_public_interface_only` | WebRTC не раскрывает локальные IP-адреса | список Яндекса |  |
| `DnsOverHttpsMode` | `automatic` | DNS-over-HTTPS через сервер из DnsOverHttpsTemplates вместо DNS Яндекса (при недоступности — обычный DNS) | список Яндекса |  |
| `DnsOverHttpsTemplates` | `https://dns.quad9.net/dns-query` | Сервер DoH (Quad9). Замените на свой при желании | список Яндекса |  |
| `HttpsOnlyMode` | `force_enabled` | Только HTTPS: предупреждение перед открытием HTTP-сайта | список Яндекса |  |
| `HttpsUpgradesEnabled` | `1` | Автоматически переключать сайты на HTTPS | список Яндекса |  |

## Предложение стать основным браузером (`default-browser-prompt`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `DefaultBrowserSettingEnabled` | `0` | Отключает проверку при запуске, которая вызывает предложение | [док. Яндекса](https://browser.yandex.ru/support/browser-corporate/ru/policy/default-browser-setting-enabled) |  |

## Поиск Google (`google-search`)

Яндекс документирует эту группу для расширенной редакции для организаций с управлением через домен или Консоль управления. Выбор Google в обычной редакции описан в [справке](../HELP.md#поиск-google).

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `DefaultSearchProviderEnabled` | `1` | Включает управляемый поиск по умолчанию | [док. Яндекса](https://browser.yandex.ru/support/browser-corporate/ru/policy/default-search-provider-enabled) | да |
| `DefaultSearchProviderName` | `Google` | Задаёт отображаемое имя поисковой системы | [док. Яндекса](https://browser.yandex.ru/support/browser-corporate/ru/policy/default-search-provider-name) | да |
| `DefaultSearchProviderSearchURL` | `https://www.google.com/search?q={searchTerms}` | Направляет запрос в Google | [док. Яндекса](https://browser.yandex.ru/support/browser-corporate/ru/policy/default-search-provider-search-url) | да |

## Стартовая страница (`start-page`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `HomepageLocation` | URL установленного `blank.html` | Пустая домашняя страница | док. Яндекса | да |
| `NewTabPageLocation` | URL установленного `blank.html` | Пустая страница в новой вкладке и новом окне | док. Яндекса | да |
| `RestoreOnStartup` | `4` | При обычном запуске открыть заданный список страниц | док. Яндекса | да |
| `RestoreOnStartupURLs` | Список из URL установленного `blank.html` | Единственная стартовая страница | док. Яндекса | да |

## Разрешения сайтов (`permissions`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `DefaultGeolocationSetting` | `2` | Сайтам запрещено запрашивать геолокацию | список Яндекса |  |
| `DefaultSensorsSetting` | `2` | Сайтам запрещён доступ к датчикам | список Яндекса |  |
| `DefaultNotificationsSetting` | `2` | Сайтам запрещено присылать уведомления | список Яндекса |  |

## Фон и автозапуск (`background`)

| Политика | Значение | Что делает | Источник | Домен |
|---|---|---|---|---|
| `BackgroundModeEnabled` | `0` | Браузер не работает в фоне после закрытия окон | список Яндекса |  |
| `EnableMediaRouter` | `0` | Отключить Cast и поиск устройств в локальной сети | список Яндекса |  |

## Сертификаты (`RussianCA` в settings.json)

| Политика | Режим | Значение |
|---|---|---|
| `CADistrustedCertificates` | Constrained | корневой Russian Trusted Root CA — отключает встроенное доверие Яндекса |
| `CACertificatesWithConstraints` | Constrained | Russian Trusted Sub CA 2022 и 2024 с `permitted_dns_names` из настроек |
| `CADistrustedCertificates` | Distrust | корневой сертификат НУЦ. Проверьте фактическое поведение через SelfTest.cmd |
