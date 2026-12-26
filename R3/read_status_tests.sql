-- OldVK: R3 — автоматические тесты статусов прочтения (FR-20, FR-21).
-- Запускать после read_status_operations.sql.
-- Все тестовые данные откатываются в конце.

BEGIN;

DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
    v_c BIGINT;

    v_dialog_ab BIGINT;
    v_dialog_ac BIGINT;

    v_m1 BIGINT;
    v_m2 BIGINT;
    v_m3 BIGINT;
    v_m4 BIGINT;

    v_count BIGINT;
    v_marked BIGINT;
    v_read_at TIMESTAMPTZ;
    v_err_caught BOOLEAN;
    v_suffix TEXT := txid_current()::TEXT;
    v_missing BIGINT := -1;
BEGIN
    -- Создание независимых тестовых пользователей.
    v_a := auth.register_user(
    'r3.read.a.' || v_suffix || '@example.invalid',
    'test_hash_a',
    'Иван',
    'Тестов',
    NULL,
    NULL,
    NULL
    );

    v_b := auth.register_user(
        'r3.read.b.' || v_suffix || '@example.invalid',
        'test_hash_b',
        'Анна',
        'Тестова',
        NULL,
        NULL,
        NULL
    );

    v_c := auth.register_user(
        'r3.read.c.' || v_suffix || '@example.invalid',
        'test_hash_c',
        'Павел',
        'Тестов',
        NULL,
        NULL,
        NULL
    );

    IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_missing)
       OR EXISTS (SELECT 1 FROM messaging.dialogs WHERE id = v_missing) THEN
        RAISE EXCEPTION 'Тест требует отсутствия фиктивного ID -1';
    END IF;

    -- Два диалога: A-B и A-C.
    v_dialog_ab := messaging.get_or_create_dialog(v_a, v_b);
    v_dialog_ac := messaging.get_or_create_dialog(v_a, v_c);

    -- A отправляет два сообщения B.
    v_m1 := messaging.send_message(v_a, v_dialog_ab, 'Сообщение A для B номер 1');
    v_m2 := messaging.send_message(v_a, v_dialog_ab, 'Сообщение A для B номер 2');

    -- B отправляет одно сообщение A.
    v_m3 := messaging.send_message(v_b, v_dialog_ab, 'Сообщение B для A');

    -- C отправляет одно сообщение A во втором диалоге.
    v_m4 := messaging.send_message(v_c, v_dialog_ac, 'Сообщение C для A');

    -- Тест 1. Новые сообщения изначально непрочитанные.
    IF EXISTS (
        SELECT 1
        FROM messaging.messages
        WHERE id IN (v_m1, v_m2, v_m3, v_m4)
          AND read_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'FR-20: новые сообщения должны иметь read_at IS NULL';
    END IF;

    RAISE NOTICE 'OK T01 — новые сообщения изначально непрочитанные';

    -- Тест 2. Счётчик учитывает только входящие сообщения.
    IF messaging.get_unread_messages_count(v_a) <> 2
       OR messaging.get_unread_messages_count(v_b) <> 2
       OR messaging.get_unread_messages_count(v_c) <> 0 THEN
        RAISE EXCEPTION 'FR-21: неверный начальный счётчик непрочитанных сообщений';
    END IF;

    RAISE NOTICE 'OK T02 — подсчёт входящих сообщений для всех пользователей';

    -- Тест 3. B отмечает два входящих сообщения A как прочитанные.
    v_marked := messaging.mark_dialog_as_read(v_b, v_dialog_ab);

    IF v_marked <> 2 THEN
        RAISE EXCEPTION 'FR-20: ожидалось 2 прочитанных сообщения, получено %', v_marked;
    END IF;

    IF EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE id IN (v_m1, v_m2) AND read_at IS NULL
    ) THEN
        RAISE EXCEPTION 'FR-20: входящие сообщения B не отмечены прочитанными';
    END IF;

    -- Собственное сообщение B не должно измениться.
    IF NOT EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE id = v_m3 AND read_at IS NULL
    ) THEN
        RAISE EXCEPTION 'FR-20: собственное сообщение B было ошибочно отмечено прочитанным';
    END IF;

    RAISE NOTICE 'OK T03 — отмечаются только входящие сообщения';

    -- Тест 4. Повторная отметка не обновляет уже прочитанные сообщения.
    SELECT read_at INTO v_read_at
    FROM messaging.messages
    WHERE id = v_m1;

    v_marked := messaging.mark_dialog_as_read(v_b, v_dialog_ab);

    IF v_marked <> 0
       OR (SELECT read_at FROM messaging.messages WHERE id = v_m1)
          IS DISTINCT FROM v_read_at THEN
        RAISE EXCEPTION 'FR-20: повторная отметка изменила уже прочитанное сообщение';
    END IF;

    RAISE NOTICE 'OK T04 — повторная отметка идемпотентна';

    -- Тест 5. После прочтения B его счётчик равен нулю.
    IF messaging.get_unread_messages_count(v_b) <> 0 THEN
        RAISE EXCEPTION 'FR-21: счётчик B должен быть равен 0';
    END IF;

    -- Счётчик A по-прежнему учитывает входящие от B и C.
    IF messaging.get_unread_messages_count(v_a) <> 2 THEN
        RAISE EXCEPTION 'FR-21: собственные исходящие сообщения ошибочно учтены для A';
    END IF;

    RAISE NOTICE 'OK T05 — счётчики обновляются после прочтения';

    -- Тест 6. A отмечает входящее сообщение B в первом диалоге.
    v_marked := messaging.mark_dialog_as_read(v_a, v_dialog_ab);

    IF v_marked <> 1
       OR messaging.get_unread_messages_count(v_a) <> 1 THEN
        RAISE EXCEPTION 'FR-20/21: неверная отметка или счётчик после прочтения';
    END IF;

    RAISE NOTICE 'OK T06 — прочтение сообщения в обратном направлении';

    -- Тест 7. A отмечает входящее сообщение C во втором диалоге.
    v_marked := messaging.mark_dialog_as_read(v_a, v_dialog_ac);

    IF v_marked <> 1
       OR messaging.get_unread_messages_count(v_a) <> 0 THEN
        RAISE EXCEPTION 'FR-20/21: неверный результат для второго диалога';
    END IF;

    RAISE NOTICE 'OK T07 — прочтение сообщений в нескольких диалогах';

    -- Тест 8. Посторонний пользователь не может отмечать сообщения.
    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.mark_dialog_as_read(v_c, v_dialog_ab);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-06: посторонний пользователь смог отметить сообщения';
    END IF;

    RAISE NOTICE 'OK T08 — запрет прочтения чужого диалога (42501)';

    -- Тест 9. NULL в параметрах отклоняется.
    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.mark_dialog_as_read(NULL, v_dialog_ab);
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-20: NULL actor_id не отклонён';
    END IF;

    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.mark_dialog_as_read(v_a, NULL);
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-20: NULL dialog_id не отклонён';
    END IF;

    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.get_unread_messages_count(NULL);
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-21: NULL actor_id не отклонён';
    END IF;

    RAISE NOTICE 'OK T09 — отклонение NULL параметров (22004)';

    -- Тест 10. Несуществующие пользователь и диалог отклоняются.
    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.mark_dialog_as_read(v_missing, v_dialog_ab);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-20: несуществующий пользователь не отклонён';
    END IF;

    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.mark_dialog_as_read(v_a, v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-20: несуществующий диалог не отклонён';
    END IF;

    v_err_caught := FALSE;

    BEGIN
        PERFORM messaging.get_unread_messages_count(v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-21: несуществующий пользователь не отклонён';
    END IF;

    RAISE NOTICE 'OK T10 — отклонение несуществующих объектов (P0002)';

    RAISE NOTICE 'R3: все 10 проверок FR-20 и FR-21 прошли успешно';
END;
$$;

ROLLBACK;