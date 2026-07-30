# LogQL, дашборд и алерты

## 1. Искомые ошибки и LogQL

| # | Лог | Job (метка) | Искомая строка |
|---|-----|-------------|-----------------|
| 1 | `plugin-Resto.Front.Api.OnlineMarkingVerificationPlugin*.log` | `onlinemarking` | `Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ` |
| 2 | `Messages.log` | `messages` | `Превышен таймаут проверки кода маркировки в ГИС МТ и ЛМ ЧЗ` |

Базовые запросы (Explore / панель Logs):

```logql
{job="onlinemarking"} |= "Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ"
```

```logql
{job="messages"} |= "Превышен таймаут проверки кода маркировки в ГИС МТ и ЛМ ЧЗ"
```

По конкретной кассе:

```logql
{job="onlinemarking", cashbox="Касса-01"} |= "Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ"
```

Счётчик ошибок за 5 минут по каждой кассе (используется в дашборде и алертах):

```logql
sum by (cashbox) (count_over_time({job="onlinemarking"} |= "Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ" [5m]))
```

```logql
sum by (cashbox) (count_over_time({job="messages"} |= "Превышен таймаут проверки кода маркировки в ГИС МТ и ЛМ ЧЗ" [5m]))
```

Суммарно по всем кассам за час (используется в stat-панелях дашборда):

```logql
sum(count_over_time({job="onlinemarking"} |= "Не удалось получить ответ от ГИС МТ или ЛМ ЧЗ" [1h]))
```

## 2. Дашборд `Кассы: железо и ошибки маркировки (ЧЗ)`

Файл: `server/grafana/dashboards/cashboxes-overview.json`, разворачивается автоматически
через provisioning в папку **Кассы**. Содержит:

- **Оборудование**: касс онлайн (`up`), загрузка CPU, RAM, свободное место на диске C:
  (метрики `windows_cpu_time_total`, `windows_os_physical_memory_free_bytes`,
  `windows_cs_physical_memory_bytes`, `windows_logical_disk_free_bytes`,
  `windows_logical_disk_size_bytes` - все из встроенного в Alloy `windows_exporter`).
- **Ошибки маркировки**: stat-панели со счётчиком каждой из двух ошибок за час,
  график динамики по кассам, живой поток совпадающих строк логов.
- Переменная `$cashbox` наверху дашборда - фильтр по конкретной кассе или "All".

## 3. Настройка алертов (нативный Grafana Alerting, без Telegram)

Правила уже прописаны декларативно в
`server/grafana/provisioning/alerting/marking-errors.yml` и поднимаются
автоматически при старте Grafana. Логика обоих правил одинаковая:

1. Query (A, datasource Loki): `sum by (cashbox) (count_over_time(... [5m]))`
2. Expression (C, type `threshold`): `A > 0`
3. `for: 5m` - алерт переходит в статус Firing, если условие держится 5 минут подряд.
4. `severity: critical` - метка, по которой можно строить маршрутизацию оповещений.

### Если вы хотите создать/изменить правило руками через UI

1. **Alerting → Alert rules → New alert rule**.
2. Query A: датасорс **Loki**, режим **Code**, вставьте LogQL из раздела 1
   (вариант `count_over_time`, а не просто `|=`, т.к. алертам нужны числа, не строки).
3. Expression: тип **Threshold**, `IS ABOVE 0`.
4. **Evaluation**: создайте/выберите папку "Кассы" и evaluation group с интервалом `1m`,
   `for` = `5m` (чтобы не срабатывать на одиночный "мигнувший" таймаут).
5. **Labels and notifications**: добавьте `severity=critical`, либо привяжите к contact
   point по умолчанию (Grafana managed - e-mail/webhook и т.п., без Telegram).
6. Сохраните.

### Куда приходят уведомления

По умолчанию Grafana использует встроенный контакт **grafana-default-email**
(если настроен SMTP) и показывает активные алерты в разделе **Alerting → Alert rules**
и на **Home dashboard**. Если нужен другой канал (email/webhook/SMS-провайдер и т.п.,
но не Telegram по условиям задачи) - настройте Contact point в
**Alerting → Contact points** и привяжите его в **Notification policies**.
