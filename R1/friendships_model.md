# R1 - модель данных заявок в друзья и дружеских связей

**Проект:** OldVK  
**Ответственная за блок:** Олеся  
**Требования:** FR-06, FR-07, FR-08, FR-09  
**Статус:** DDL подготовлен и проверен в PostgreSQL 17, операции и тесты добавляются следующими этапами.

## 1. Назначение блока

Блок хранит заявки в друзья и подтвержденные дружеские связи. На его основе реализуются отправка заявки, ее принятие или отклонение, просмотр списка друзей и удаление из друзей.

Таблицы ссылаются на `auth.users (id)` из блока Насти, поэтому скрипт `02_friendships.sql` запускается после `01_users_profiles.sql`.

## 2. Таблицы

| Схема | Таблица | Ответственность |
|---|---|---|
| social | friend_requests | История заявок в друзья и их статусы |
| social | friendships | Подтвержденные дружеские связи, одна строка на пару |

Заявка и дружба хранятся отдельно. Заявка описывает процесс (кто отправил, когда ответили), а дружба описывает уже существующую связь. Так список друзей строится без фильтрации по статусам.

## 3. Словарь данных

### 3.1. social.friend_requests

| Атрибут | Тип | NULL | Ключ / ограничение | По умолчанию | Назначение |
|---|---|---|---|---|---|
| id | BIGINT | Нет | PK, GENERATED ALWAYS AS IDENTITY | Автоматически | Идентификатор заявки |
| sender_id | BIGINT | Нет | FK -> auth.users(id), ON DELETE RESTRICT | - | Отправитель |
| receiver_id | BIGINT | Нет | FK -> auth.users(id), ON DELETE RESTRICT, CHECK sender_id <> receiver_id | - | Получатель |
| status | VARCHAR(20) | Нет | CHECK из списка pending, accepted, rejected, cancelled | 'pending' | Состояние заявки |
| created_at | TIMESTAMPTZ | Нет | - | CURRENT_TIMESTAMP | Время отправки |
| responded_at | TIMESTAMPTZ | Да | CHECK согласован со статусом | NULL | Время ответа или отмены |

Ограничения
- `ck_friend_requests_not_self` запрещает заявку самому себе.
- `ck_friend_requests_status` допускает только четыре статуса.
- `ck_friend_requests_responded_at` требует пустое время ответа у pending и заполненное, не раньше created_at, у остальных статусов.
- `uq_friend_requests_active_pair` - частичный уникальный индекс по паре `LEAST(sender_id, receiver_id), GREATEST(sender_id, receiver_id)` с условием `WHERE status = 'pending'`. Пары A->B и B->A дают одинаковый ключ, поэтому встречная ожидающая заявка тоже отклоняется. Завершенные заявки в индекс не попадают, после отказа можно отправить новую.
- `ix_friend_requests_receiver_status` и `ix_friend_requests_sender_status` ускоряют вывод входящих и исходящих заявок по статусу, новые сверху.

### 3.2. social.friendships

| Атрибут | Тип | NULL | Ключ / ограничение | По умолчанию | Назначение |
|---|---|---|---|---|---|
| user_low_id | BIGINT | Нет | PK (часть), FK -> auth.users(id), ON DELETE RESTRICT | - | Участник с меньшим id |
| user_high_id | BIGINT | Нет | PK (часть), FK -> auth.users(id), ON DELETE RESTRICT | - | Участник с большим id |
| created_at | TIMESTAMPTZ | Нет | - | CURRENT_TIMESTAMP | Время создания дружбы |

Ограничения
- `pk_friendships (user_low_id, user_high_id)` - одна строка на пару.
- `ck_friendships_canonical_pair` требует `user_low_id < user_high_id`. Пара всегда записывается в одном порядке, поэтому дубль (2, 1) рядом с (1, 2) невозможен, а дружба с собой (1, 1) не проходит проверку.
- `ix_friendships_user_high_id (user_high_id, user_low_id)` ускоряет поиск друзей пользователя, который в паре стоит справа. Для левой стороны работает индекс первичного ключа.

## 4. Связи между сущностями

- Пользователь может отправить и получить любое число заявок, но с одним человеком одновременно ожидает решения не больше одной.
- Пользователь может состоять в любом числе дружеских связей, связь объединяет ровно двух разных пользователей.

```mermaid
erDiagram
    AUTH_USERS ||--o{ SOCIAL_FRIEND_REQUESTS : "отправитель"
    AUTH_USERS ||--o{ SOCIAL_FRIEND_REQUESTS : "получатель"
    AUTH_USERS ||--o{ SOCIAL_FRIENDSHIPS : "user_low_id"
    AUTH_USERS ||--o{ SOCIAL_FRIENDSHIPS : "user_high_id"

    AUTH_USERS {
        bigint id PK
    }
    SOCIAL_FRIEND_REQUESTS {
        bigint id PK
        bigint sender_id FK
        bigint receiver_id FK
        varchar status
        timestamptz created_at
        timestamptz responded_at
    }
    SOCIAL_FRIENDSHIPS {
        bigint user_low_id PK, FK
        bigint user_high_id PK, FK
        timestamptz created_at
    }
```

Общая диаграмма релиза хранится в файле [er_diagram_r1.drawio](er_diagram_r1.drawio).

## 5. Обоснование решений

| Решение | Обоснование |
|---|---|
| CHECK со списком статусов вместо ENUM | Проще изменить список и повторно запускать скрипт, стиль совпадает с остальными таблицами R1. |
| Частичный уникальный индекс по канонической паре | Правило про встречные заявки контролирует сама СУБД, даже при одновременной отправке из двух сессий. |
| Каноническая пара в friendships | Симметричная связь хранится одной строкой, без риска рассинхронизации двух зеркальных записей. |
| ON DELETE RESTRICT | Совпадает с политикой `social.profiles`. Удаление аккаунтов не входит в R1, общую политику удаления команда согласует отдельно. |
| Именованные ограничения | По сообщению PostgreSQL сразу видно, какое бизнес-правило нарушено. |

## 6. Обеспечение бизнес-правил

| Правило | Как обеспечивается | Где |
|---|---|---|
| R1-BR-03 | `ck_friend_requests_not_self` | DDL |
| R1-BR-04 | `uq_friend_requests_active_pair` | DDL |
| R1-BR-05 | Список статусов через `ck_friend_requests_status`, переход только из pending через условие `WHERE status = 'pending'` в операции | DDL и этап 2 |
| R1-BR-06 | Проверка, что ответ дает именно receiver_id | Операции этапа 2 |
| R1-BR-07 | `pk_friendships` и `ck_friendships_canonical_pair` | DDL |
| R1-BR-08 | Смена статуса и вставка в friendships в одной транзакции с `SELECT ... FOR UPDATE` | Операции этапа 2 |
| R1-BR-09 | Удаление строки только при участии текущего пользователя в паре | Операции этапа 2 |
