# Загрузка Linux

Временная файловая система initramfs помогает подготовить окружение. Это точный пример для проверки чтения Markdown.

```mermaid
flowchart TD
    A[Ядро] --> B[initramfs]
    B --> C[rootfs]
```

## Временный корень

```sh
mount -t proc proc /proc
mount -t sysfs sysfs /sys
echo "Готово"
```

| Путь | Тип | Назначение |
| --- | --- | --- |
| /proc | proc | Процессы |
| /sys | sysfs | Устройства |
| /dev | devtmpfs | Файлы устройств |

## Заключение

Вторая часть документа доступна во время фонового вычисления.
