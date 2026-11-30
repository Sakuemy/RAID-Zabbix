# Мониторинг Linux software RAID (mdadm) в Zabbix

Мониторинг md-массивов на Ubuntu через **Zabbix agent 1** (`zabbix_agentd`, пассивные проверки). Шаблон рассчитан на **Zabbix server 6.0**.

Скрипт читает `/sys/block/mdX/md/*` и `/proc/mdstat`. Эти файлы доступны любому пользователю, поэтому `sudo` и права на `mdadm --detail` не нужны, а скрипт работает от пользователя `zabbix`.

## Состав

| Файл | Назначение |
|---|---|
| `mdraid.sh` | Скрипт сбора данных и low-level discovery |
| `userparameter_mdraid.conf` | UserParameter для агента |
| `template_linux_mdraid.yaml` | Шаблон Zabbix 6.0 (items, discovery, триггеры, value map) |

## Установка на сервере

```bash
sudo mkdir -p /etc/zabbix/scripts
sudo cp mdraid.sh /etc/zabbix/scripts/
sudo chmod 755 /etc/zabbix/scripts/mdraid.sh
sudo cp userparameter_mdraid.conf /etc/zabbix/zabbix_agentd.d/
sudo systemctl restart zabbix-agent
```

Предполагается, что в `/etc/zabbix/zabbix_agentd.conf` есть строка `Include=/etc/zabbix/zabbix_agentd.d/*.conf` (в пакетах Ubuntu она задана по умолчанию).

### Проверка

```bash
# скрипт напрямую
sudo -u zabbix /etc/zabbix/scripts/mdraid.sh discovery
sudo -u zabbix /etc/zabbix/scripts/mdraid.sh array md0 status

# через агент
zabbix_agentd -t 'mdraid.array[md0,status]'

# с Zabbix-сервера
zabbix_get -s <IP_сервера> -k mdraid.discovery
```

## Подключение в Zabbix

1. **Data collection → Templates → Import** и выбрать `template_linux_mdraid.yaml`.
2. Привязать шаблон **Linux MDRAID by Zabbix agent** к хосту.
3. Через несколько минут (или после ручного запуска discovery) появятся items и триггеры для каждого массива и диска.

## Ключи агента

| Ключ | Описание |
|---|---|
| `mdraid.discovery` | LLD массивов (`{#MDNAME}`, `{#MDLEVEL}`) |
| `mdraid.members.discovery` | LLD дисков-участников (`{#MDNAME}`, `{#MDDEV}`, `{#MDDISK}`) |
| `mdraid.arrays.count` | Количество md-массивов |
| `mdraid.array[mdX,<метрика>]` | Метрика массива |
| `mdraid.member[mdX,dev-xxx,<метрика>]` | Метрика диска массива |

Метрики массива: `status`, `array_state`, `level`, `mdstat`, `size`, `raid_disks`, `active_disks`, `spare_disks`, `failed_disks`, `degraded`, `sync_action`, `sync_progress`, `sync_speed`, `mismatch_cnt`.

Метрики диска: `state`, `errors`, `slot`.

### Итоговый статус массива (`status`)

| Значение | Смысл |
|---|---|
| 0 | OK |
| 1 | Идёт sync или check |
| 2 | Деградирован (не хватает диска или есть `faulty`) |
| 3 | Неактивен или отказ (`inactive` / `broken`) |

## Триггеры

| Приоритет | Условие |
|---|---|
| Disaster | Массив неактивен или отказал |
| High | Массив деградирован |
| High | Количество md-массивов уменьшилось |
| Average | Диск в состоянии `faulty` |
| Warning | `mismatch_cnt` больше `{$MDRAID.MISMATCH.MAX}` |
| Warning | Растёт число исправленных ошибок чтения на диске (закрывается вручную) |
| Warning | Нет данных дольше `{$MDRAID.NODATA.TIMEOUT}` |
| Info | Идёт `resync`, `recover` или `reshape` |

Плановая проверка `check` (в Ubuntu `checkarray` запускается раз в месяц) триггер не вызывает.

## Макросы шаблона

| Макрос | По умолчанию | Описание |
|---|---|---|
| `{$MDRAID.MISMATCH.MAX}` | `0` | Допустимое значение `mismatch_cnt` |
| `{$MDRAID.NODATA.TIMEOUT}` | `15m` | Время отсутствия данных до срабатывания триггера |

## Особенности

- **Исчезновение массива.** Если массив пропал из системы, LLD удалит его items только через `lifetime` (7 дней). Поэтому в шаблоне есть триггер на уменьшение `mdraid.arrays.count`.
- **RAID0 и linear.** Для них в sysfs нет файлов `degraded`, `sync_action` и `mismatch_cnt`, и скрипт подставляет значения по умолчанию. Отказ такого массива определяется по `array_state` и `faulty`-дискам.
- **`mismatch_cnt` на RAID1/10.** Небольшие ненулевые значения возможны из-за swap и временных файлов. При необходимости увеличьте `{$MDRAID.MISMATCH.MAX}`.
- **Безопасные параметры.** Имена вида `md0` и `dev-sda1` проходят проверку агента при `UnsafeUserParameters=0` (значение по умолчанию). Скрипт дополнительно проверяет имена регулярными выражениями.
- **Неподдерживаемые запросы.** Для неверного массива, диска или метрики скрипт возвращает `ZBX_NOTSUPPORTED`.

## Что делать при срабатывании

```bash
cat /proc/mdstat
sudo mdadm --detail /dev/md0

# замена сбойного диска
sudo mdadm /dev/md0 --fail /dev/sdb1      # если ещё не помечен как faulty
sudo mdadm /dev/md0 --remove /dev/sdb1
sudo mdadm /dev/md0 --add /dev/sdc1

# проверка SMART
sudo smartctl -a /dev/sdb
```

Запуск проверки или исправления несовпадений:

```bash
echo check  | sudo tee /sys/block/md0/md/sync_action
echo repair | sudo tee /sys/block/md0/md/sync_action
```

## Тестирование без реального RAID

Скрипт поддерживает переменные окружения для подмены путей, например, для проверки на тестовой копии sysfs:

```bash
MDRAID_SYSFS=/tmp/fake/sys MDRAID_MDSTAT=/tmp/fake/mdstat bash mdraid.sh discovery
```

## Требования

- Ubuntu с массивами Linux md (mdadm)
- Zabbix agent 1 (`zabbix-agent`, не agent2)
- Zabbix server 6.0
- bash и awk (есть в стандартной установке Ubuntu)
