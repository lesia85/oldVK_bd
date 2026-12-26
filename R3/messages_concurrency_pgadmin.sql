-- oldvk R3 - сценарий демонстрации конкурентного доступа к сообщениям личных диалогов в pgAdmin (2 вкладки)
-- файл не запускать целиком - открыть две вкладки Query Tool (вкладка A и вкладка B)
-- и выполнять нужные блоки по очереди, выделяя блок мышью и нажимая F5
-- запускать после R3/02_messages.sql, R3/dialogs_operations.sql и R3/messages_operations.sql

-- шаг 0, подготовка тестовых пользователей и диалогов (вкладка A)
-- создаются три отдельных пользователя conc.messages.a, conc.messages.b и conc.messages.c, чтобы не трогать seed
-- для одной пары пользователей разрешен только один диалог, поэтому для трех сценариев нужны три пары
-- диалог a и b - для сценария 1, диалог a и c - для сценария 2, диалог b и c - для сценария 3
DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
    v_c BIGINT;
BEGIN
    SELECT id INTO v_a FROM auth.users WHERE email = 'conc.messages.a@oldvk.local';
    IF v_a IS NULL THEN
        v_a := auth.register_user(
            'conc.messages.a@oldvk.local', 'demo_hash_a', 'Антон', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    SELECT id INTO v_b FROM auth.users WHERE email = 'conc.messages.b@oldvk.local';
    IF v_b IS NULL THEN
        v_b := auth.register_user(
            'conc.messages.b@oldvk.local', 'demo_hash_b', 'Борис', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    SELECT id INTO v_c FROM auth.users WHERE email = 'conc.messages.c@oldvk.local';
    IF v_c IS NULL THEN
        v_c := auth.register_user(
            'conc.messages.c@oldvk.local', 'demo_hash_c', 'Вера', 'Гонкина', NULL, 'Пермь', NULL
        );
    END IF;

    -- удаление прошлых тестовых сообщений и диалогов этих пользователей, чтобы повторный запуск начинался с чистых диалогов
    DELETE FROM messaging.messages
    WHERE dialog_id IN (
        SELECT d.id FROM messaging.dialogs AS d
        WHERE d.user_low_id IN (v_a, v_b, v_c)
           OR d.user_high_id IN (v_a, v_b, v_c)
    );

    DELETE FROM messaging.dialogs
    WHERE user_low_id IN (v_a, v_b, v_c)
       OR user_high_id IN (v_a, v_b, v_c);

    -- по одному пустому диалогу на каждый сценарий
    PERFORM messaging.get_or_create_dialog(v_a, v_b);
    PERFORM messaging.get_or_create_dialog(v_a, v_c);
    PERFORM messaging.get_or_create_dialog(v_b, v_c);
END;
$$;

-- просмотр подготовленных id пользователей и диалогов
-- ожидается 3 диалога без сообщений
SELECT
    d.id AS dialog_id,
    d.user_low_id,
    d.user_high_id,
    (SELECT COUNT(*) FROM messaging.messages AS m WHERE m.dialog_id = d.id) AS messages_count
FROM messaging.dialogs AS d
WHERE d.user_low_id IN (
        SELECT id FROM auth.users
        WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
    )
  AND d.user_high_id IN (
        SELECT id FROM auth.users
        WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
    )
ORDER BY d.id;


-- сценарий 1 - одновременная отправка сообщений обоими участниками в один диалог (FR-17, FOR SHARE)

-- шаг 1.1 (вкладка A) - начать транзакцию и отправить сообщение от пользователя conc.messages.a, но пока не делать COMMIT;
-- внутри messaging.send_message строка диалога блокируется через SELECT ... FOR SHARE
-- ожидается возврат id нового сообщения
BEGIN;
SELECT messaging.send_message(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
    messaging.get_or_create_dialog(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local')
    ),
    'conc.messages сценарий 1, сообщение от a'
) AS message_id_a;

-- шаг 1.2 (вкладка B) - пока вкладка A не сделала COMMIT, отправить сообщение в тот же диалог от пользователя conc.messages.b;
-- блокировка FOR SHARE совместима с другой блокировкой FOR SHARE, поэтому вкладка B не ждет вкладку A
-- ожидается, что запрос во вкладке B сразу завершается и возвращает id нового сообщения без взаимной блокировки
BEGIN;
SELECT messaging.send_message(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
    messaging.get_or_create_dialog(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local')
    ),
    'conc.messages сценарий 1, сообщение от b'
) AS message_id_b;

-- шаг 1.3 (вкладка A) - зафиксировать транзакцию
COMMIT;

-- шаг 1.4 (вкладка B) - зафиксировать транзакцию
COMMIT;

-- шаг 1.5 (любая вкладка) - проверить, что оба сообщения сохранены и выводятся в хронологическом порядке
-- ожидается messages_count = 2 и две строки истории от старых к новым с именами отправителей
SELECT COUNT(*) AS messages_count
FROM messaging.messages AS m
WHERE m.body LIKE 'conc.messages сценарий 1%';

SELECT l.message_id, l.sender_id, l.first_name, l.last_name, l.body, l.created_at, l.read_at
FROM messaging.list_dialog_messages(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
    messaging.get_or_create_dialog(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local')
    )
) AS l;


-- сценарий 2 - отправка сообщения раньше удаления диалога (FOR SHARE и DELETE, ON DELETE RESTRICT)

-- шаг 2.1 (вкладка A) - начать транзакцию и отправить сообщение в диалог a и c, но пока не делать COMMIT;
-- строка диалога блокируется через FOR SHARE до конца транзакции
-- ожидается возврат id нового сообщения
BEGIN;
SELECT messaging.send_message(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
    messaging.get_or_create_dialog(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
    ),
    'conc.messages сценарий 2, сообщение до удаления диалога'
) AS message_id_a;

-- шаг 2.2 (вкладка B) - пока вкладка A не сделала COMMIT, попытаться удалить этот же диалог;
-- удаление DELETE блокирует строку диалога, а эта блокировка несовместима с FOR SHARE вкладки A,
-- поэтому вкладка B останавливается в ожидании
-- ожидается, что запрос во вкладке B не завершается и показывает выполнение
BEGIN;
DELETE FROM messaging.dialogs
WHERE id = messaging.get_or_create_dialog(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
    (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
);

-- шаг 2.3 (вкладка A) - зафиксировать отправку сообщения;
-- сразу после этого вкладка B разблокируется, попытается удалить диалог и получит ошибку
-- внешнего ключа fk_messages_dialog "update or delete on table "dialogs" violates RESTRICT setting of foreign key constraint" (код 23001)
COMMIT;

-- шаг 2.4 (вкладка B) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 2.5 (любая вкладка) - проверить результат
-- ожидается dialogs_count = 1 и messages_count = 1, диалог и сообщение сохранились
SELECT
    (
        SELECT COUNT(*) FROM messaging.dialogs AS d
        WHERE d.id = messaging.get_or_create_dialog(
            (SELECT id FROM auth.users WHERE email = 'conc.messages.a@oldvk.local'),
            (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
        )
    ) AS dialogs_count,
    (
        SELECT COUNT(*) FROM messaging.messages
        WHERE body = 'conc.messages сценарий 2, сообщение до удаления диалога'
    ) AS messages_count;


-- сценарий 3 - удаление пустого диалога раньше отправки сообщения (FOR SHARE и DELETE)

-- шаг 3.1 (вкладка A) - начать транзакцию и удалить пустой диалог b и c, но пока не делать COMMIT;
-- ожидается DELETE 1
BEGIN;
DELETE FROM messaging.dialogs
WHERE user_low_id = LEAST(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
    )
  AND user_high_id = GREATEST(
        (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
        (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
    );

-- шаг 3.2 (вкладка B) - пока вкладка A не сделала COMMIT, отправить сообщение в этот же диалог;
-- id диалога находится заранее, потому что после удаления диалога get_or_create_dialog создал бы новый диалог
-- блокировка FOR SHARE в messaging.send_message ждет завершения DELETE вкладки A,
-- поэтому вкладка B останавливается в ожидании
-- ожидается, что запрос во вкладке B не завершается и показывает выполнение
BEGIN;
SELECT messaging.send_message(
    (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
    (
        SELECT d.id
        FROM messaging.dialogs AS d
        WHERE d.user_low_id = LEAST(
                (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
                (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
            )
          AND d.user_high_id = GREATEST(
                (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
                (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
            )
    ),
    'conc.messages сценарий 3, сообщение после удаления диалога'
) AS message_id_b;

-- шаг 3.3 (вкладка A) - зафиксировать удаление пустого диалога;
-- сразу после этого вкладка B разблокируется, не найдет диалог и получит ошибку
-- "Диалог не найден" (код P0002), поэтому сообщение в удаленный диалог не появится
COMMIT;

-- шаг 3.4 (вкладка B) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 3.5 (любая вкладка) - проверить результат
-- ожидается dialogs_count = 0 и messages_count = 0
SELECT
    (
        SELECT COUNT(*) FROM messaging.dialogs AS d
        WHERE d.user_low_id = LEAST(
                (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
                (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
            )
          AND d.user_high_id = GREATEST(
                (SELECT id FROM auth.users WHERE email = 'conc.messages.b@oldvk.local'),
                (SELECT id FROM auth.users WHERE email = 'conc.messages.c@oldvk.local')
            )
    ) AS dialogs_count,
    (
        SELECT COUNT(*) FROM messaging.messages
        WHERE body = 'conc.messages сценарий 3, сообщение после удаления диалога'
    ) AS messages_count;


-- очистка тестовых данных после демонстрации (вкладка A)
-- сначала удаляются тестовые сообщения, затем диалоги, профили и тестовые пользователи,
-- потому что на messaging.dialogs, messaging.messages и auth.users стоит ON DELETE RESTRICT
BEGIN;

DELETE FROM messaging.messages
WHERE dialog_id IN (
    SELECT d.id FROM messaging.dialogs AS d
    WHERE d.user_low_id IN (
            SELECT id FROM auth.users
            WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
        )
       OR d.user_high_id IN (
            SELECT id FROM auth.users
            WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
        )
);

DELETE FROM messaging.dialogs
WHERE user_low_id IN (
        SELECT id FROM auth.users
        WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
    )
   OR user_high_id IN (
        SELECT id FROM auth.users
        WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
    );

DELETE FROM social.profiles
WHERE user_id IN (
    SELECT id FROM auth.users
    WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
);

DELETE FROM auth.users
WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local');

COMMIT;

-- проверка очистки
-- ожидается messages_count = 0, dialogs_count = 0, users_count = 0
SELECT
    (SELECT COUNT(*) FROM messaging.messages WHERE body LIKE 'conc.messages%') AS messages_count,
    (
        SELECT COUNT(*) FROM messaging.dialogs AS d
        WHERE d.user_low_id IN (
                SELECT id FROM auth.users
                WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
            )
           OR d.user_high_id IN (
                SELECT id FROM auth.users
                WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
            )
    ) AS dialogs_count,
    (
        SELECT COUNT(*) FROM auth.users
        WHERE email IN ('conc.messages.a@oldvk.local', 'conc.messages.b@oldvk.local', 'conc.messages.c@oldvk.local')
    ) AS users_count;
