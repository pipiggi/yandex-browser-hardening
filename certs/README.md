# Сертификаты НУЦ Минцифры

Скрипт ищет сертификаты здесь, потом в кеше `%ProgramData%\YandexBrowserHardening\certs`,
и только потом скачивает с gosuslugi (gu-st.ru). Любой найденный или скачанный файл
принимается, только если его SHA-256 отпечаток совпадает с `config/settings.json`.

| Файл | Что это | SHA-256 отпечаток |
|---|---|---|
| `russian_trusted_root_ca.pem` | Russian Trusted Root CA (корневой, до 27.02.2032) | `D2:6D:2D:02:31:B7:C3:9F:92:CC:73:85:12:BA:54:10:35:19:E4:40:5D:68:B5:BD:70:3E:97:88:CA:8E:CF:31` |
| `russian_trusted_sub_ca.cer` | Russian Trusted Sub CA, выпуск 2022 (до 06.03.2027) | `BB:BD:E2:10:3E:79:0B:99:9E:C6:2B:D0:3C:F6:25:A5:A2:E7:C3:16:E1:0A:FE:6A:49:0E:ED:EA:D8:B3:FD:9B` |
| `russian_trusted_sub_ca_2024.cer` | Russian Trusted Sub CA, выпуск 2024 (до 19.07.2029) | `21:55:78:50:36:C9:00:DB:B5:F1:BB:2A:15:69:C8:0C:55:59:5B:D6:BF:94:86:7A:29:BB:DD:BC:7D:88:A3:F2` |

Корневой сертификат уже лежит в репозитории — он взят из открытого патча Яндекса
[yandex/domestic-roots-patch](https://github.com/yandex/domestic-roots-patch), отпечаток сверен.

Выпускающие (Sub CA) скачиваются при первом запуске. Чтобы скрипт работал без сети,
скачайте их с https://www.gosuslugi.ru/crt, положите сюда (имя файла не важно, формат PEM или DER)
и закоммитьте. Проверить отпечаток вручную:

```
certutil -hashfile russian_trusted_sub_ca_2024.cer SHA256
```

Для DER-файла это совпадёт с отпечатком сертификата. Для PEM используйте
`openssl x509 -in файл -noout -fingerprint -sha256`.

ГОСТ-сертификаты НУЦ («Минцифры России НУЦ подчиненный (ГОСТ)») здесь не используются:
TLS по ГОСТ в Яндекс Браузере работает через КриптоПро и отдельный механизм.
