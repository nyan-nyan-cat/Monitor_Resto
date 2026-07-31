# Resto Marking Monitor

![Docker](https://img.shields.io/badge/docker-%230db7ed.svg?style=for-the-badge&logo=docker&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-E6522C?style=for-the-badge&logo=Prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/grafana-%23F46800.svg?style=for-the-badge&logo=grafana&logoColor=white)
![PowerShell](https://img.shields.io/badge/PowerShell-%235391FE.svg?style=for-the-badge&logo=powershell&logoColor=white)

Лёгковесный мониторинг кассовых моноблоков (Windows) за NAT:
метрики железа + отслеживание ошибок интеграции **«ТС ПИОТ»** с ГИС МТ / Честным
знаком, из-за которых владельцы получают штрафы от ФНС и ЧЗ.

Push-модель: кассы сами отправляют данные на центральный сервер с белым IP —
никакие входящие порты на кассах открывать не нужно, IP касс не важен.

## Архитектура

```
┌─────────────────────────┐        HTTPS (push, исходящий трафик)
│  Касса №1 (Windows)      │ ───────────────────────────┐
│  Grafana Alloy (служба)  │                             │
│   - windows_exporter     │                             ▼
│   - читает 2 лога ЧЗ     │                    ┌──────────────────────┐
└─────────────────────────┘                     │  Центральный сервер   │
┌─────────────────────────┐                     │  (белый IP)           │
│  Касса №2 (Windows)      │ ───────────────────▶│                      │
│  ...                     │                     │  nginx (TLS+Basic)   │
└─────────────────────────┘                     │   ├─ Prometheus       │
            ...                                  │   ├─ Loki             │
┌─────────────────────────┐                     │   └─ Grafana          │
│  Касса №N (Windows)      │ ───────────────────▶│      (дашборды+алерты)│
└─────────────────────────┘                     └──────────────────────┘
```

- **Prometheus** — хранит метрики железа (CPU/RAM/диск), принимает их через
  `remote_write` (Push).
- **Loki** — хранит логи, принимает их через Loki Push API.
- **Grafana** — дашборды и алерты (нативный Grafana Alerting, без Telegram).
- **nginx** — единственный сервис, торчащий наружу; терминирует TLS и
  защищает push-эндпоинты Basic Auth’ом.
- **Grafana Alloy** на кассах — единый агент (заменяет Promtail +
  windows_exporter), собирает метрики и логи и пушит их на сервер.

## Что ищем в логах

| Лог | Ошибка |
|---|---|
| `plugin-Resto.Front.Api.OnlineMarkingVerificationPlugin*.log` | `Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ` |
| `Messages.log` | `Превышен таймаут проверки кода маркировки в ГИС МТ и ЛМ ЧЗ` |

Подробные LogQL-запросы, структура дашборда и настройка алертов — в
[`docs/MONITORING.md`](docs/MONITORING.md).

## Структура репозитория

```
.
├── docker-compose.yml            # весь серверный стек
├── .env.example                  # переменные для docker-compose
├── server/
│   ├── prometheus/prometheus.yml
│   ├── loki/loki-config.yml
│   ├── grafana/
│   │   ├── provisioning/         # datasources, dashboards, alert rules
│   │   └── dashboards/cashboxes-overview.json
│   └── nginx/
│       ├── nginx.conf            # TLS + Basic Auth reverse proxy
│       └── setup-tls-and-auth.sh # генерация сертификата и .htpasswd
├── client/
│   ├── Install-Monitoring.ps1    # установка на кассу
│   ├── Uninstall-Monitoring.ps1
│   └── config.alloy.template     # шаблон конфига Alloy (для справки)
└── docs/MONITORING.md            # LogQL, дашборд, алерты
```

## Установка

### Шаг 1. Сервер (Docker, белый IP)

```bash
git clone <URL_этого_репозитория>
cd resto-marking-monitor
cp .env.example .env
nano .env   # задайте пароль Grafana и домен/IP сервера

# Сгенерировать самоподписанный TLS-сертификат и логин/пароль для касс:
./server/nginx/setup-tls-and-auth.sh <IP_или_домен_сервера> alloy_pusher "СложныйПароль123!"

docker compose up -d
```

Откройте `https://<IP_сервера>/` — это Grafana (логин/пароль из `.env`).
Дашборд «Кассы: железо и ошибки маркировки (ЧЗ)» появится автоматически
в папке **Кассы**.

> У вас самоподписанный сертификат — браузер и Alloy на кассах будут
> предупреждать об этом. Если есть домен, замените
> `server/nginx/certs/fullchain.pem`/`privkey.pem` на сертификат от
> Let's Encrypt (certbot) и на кассах отвечайте «Нет» на вопрос про
> самоподписанный сертификат.

### Шаг 2. Касса (Windows)

Всё, что нужно кассиру/админу на кассе:

1. **Скопируйте** папку `client/` (или хотя бы `Install-Monitoring.ps1`) на флешку.
2. **Запустите** `Install-Monitoring.ps1` от имени администратора
   (правой кнопкой → «Выполнить с PowerShell» с правами администратора).
3. **Введите**, когда спросит:
   - IP/домен центрального сервера;
   - имя пользователя Windows, под которым запущен кассовый софт;
   - логин/пароль push-авторизации (тот, что вы сгенерировали на шаге 1);
   - самоподписанный ли сертификат (да, если использовали `setup-tls-and-auth.sh`).
4. **Готово** — через 1-2 минуты касса появится на дашборде в Grafana как
   «онлайн».

Никаких портов открывать не нужно: Alloy работает по Push-модели
(исходящий HTTPS), поэтому находящиеся за NAT кассы с неизвестными IP
подключаются без проблем.

Чтобы удалить мониторинг с кассы — запустите `Uninstall-Monitoring.ps1`
от имени администратора.

### Шаг 3. Алерты

Правила алертов на обе ошибки маркировки уже включены в проект
(`server/grafana/provisioning/alerting/marking-errors.yml`) и поднимаются
автоматически вместе с Grafana. Как их посмотреть/поправить и как настроить
получателей — см. [`docs/MONITORING.md`](docs/MONITORING.md#3-настройка-алертов-нативный-grafana-alerting-без-telegram).

## Безопасность (production-ready чеклист)

- [x] Push-эндпоинты (`/api/v1/write`, `/loki/api/v1/push`) закрыты Basic Auth
      через nginx — сами Prometheus/Loki наружу не торчат.
- [x] Порт наружу — только 80/443 (nginx); Prometheus (9090), Loki (3100) и
      Grafana (3000) видны только внутри docker-сети.
- [ ] **Обязательно смените** пароль администратора Grafana и push-логин/пароль
      в `.env` / `setup-tls-and-auth.sh` перед продакшеном.
- [ ] Если есть домен — замените самоподписанный сертификат на Let's Encrypt.
- [ ] Настройте регулярный бэкап volume’ов `prometheus_data`, `loki_data`,
      `grafana_data` (например, `docker run --rm -v resto-marking-monitor_grafana_data:/data ...`).
- [ ] Ограничьте `retention_period` в Loki (`server/loki/loki-config.yml`) и
      `--storage.tsdb.retention.time` в Prometheus (`.env`) под свои задачи по
      месту на диске.

---
## 💬 Обратная связь
Если возникли вопросы по настройке или есть идеи по улучшению и исправлению — пишите в Telegram:  
[![Telegram](https://img.shields.io/badge/Telegram-Contact-2CA5E0?style=for-the-badge&logo=telegram&logoColor=white)](https://t.me/ruslannefedov)
