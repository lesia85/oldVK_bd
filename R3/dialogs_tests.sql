-- OldVK: R3 — автоматические тесты диалогов (FR-16, FR-18).
-- Запустить целиком после DDL и операций, на тестовой БД с R1.
-- Тестовые пользователи и диалоги откатываются в конце.
-- Значения identity могут пропускаться даже при откате.

BEGIN;

DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
    v_c BIGINT;
    v_d BIGINT;
    v_ab BIGINT;
    v_ac BIGINT;
    v_suffix TEXT := txid_current()::TEXT;
    v_ids BIGINT[];
    v_missing BIGINT := -1;
BEGIN
    v_a := auth.register_user('r3.dialog.a.' || v_suffix || '@example.invalid',
                              'test_hash_a', 'Иван', 'Тестов');
    v_b := auth.register_user('r3.dialog.b.' || v_suffix || '@example.invalid',
                              'test_hash_b', 'Анна', 'Тестова');
    v_c := auth.register_user('r3.dialog.c.' || v_suffix || '@example.invalid',
                              'test_hash_c', 'Павел', 'Тестов');
    v_d := auth.register_user('r3.dialog.d.' || v_suffix || '@example.invalid',
                              'test_hash_d', 'Мария', 'Тестова');

    IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_missing)
       OR EXISTS (SELECT 1 FROM messaging.dialogs WHERE id = v_missing) THEN
        RAISE EXCEPTION 'Тест требует отсутствия фиктивного ID -1';
    END IF;

    -- D01. Создание диалога.
    v_ab := messaging.get_or_create_dialog(v_a, v_b);
    IF v_ab IS NULL OR NOT EXISTS (
        SELECT 1 FROM messaging.dialogs
        WHERE id = v_ab AND user_low_id = LEAST(v_a, v_b)
          AND user_high_id = GREATEST(v_a, v_b) AND created_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'D01: диалог не создан';
    END IF;
    RAISE NOTICE 'OK D01 — создание диалога';

    -- D02. Повторный вызов не создает новый диалог.
    IF messaging.get_or_create_dialog(v_a, v_b) IS DISTINCT FROM v_ab THEN
        RAISE EXCEPTION 'D02: создан дубликат';
    END IF;
    RAISE NOTICE 'OK D02 — повторное создание возвращает прежний ID';

    -- D03. Обратный порядок участников дает тот же ID.
    IF messaging.get_or_create_dialog(v_b, v_a) IS DISTINCT FROM v_ab
       OR (SELECT COUNT(*) FROM messaging.dialogs
           WHERE user_low_id = LEAST(v_a,v_b)
             AND user_high_id = GREATEST(v_a,v_b)) <> 1 THEN
        RAISE EXCEPTION 'D03: обратная пара создала дубликат';
    END IF;
    RAISE NOTICE 'OK D03 — каноническая пара';

    -- D04. Запрет диалога с самим собой.
    BEGIN
        PERFORM messaging.get_or_create_dialog(v_a, v_a);
        RAISE EXCEPTION 'D04: разрешен диалог с самим собой';
    EXCEPTION WHEN invalid_parameter_value THEN
        RAISE NOTICE 'OK D04 — отказ (22023)';
    END;

    -- D05. Запрет NULL вместо участника.
    BEGIN
        PERFORM messaging.get_or_create_dialog(v_a, NULL);
        RAISE EXCEPTION 'D05: разрешен отсутствующий параметр';
    EXCEPTION WHEN invalid_parameter_value THEN
        RAISE NOTICE 'OK D05 — отказ (22023)';
    END;

    -- D06. Не существующий пользователь.
    BEGIN
        PERFORM messaging.get_or_create_dialog(v_a, v_missing);
        RAISE EXCEPTION 'D06: разрешен несуществующий участник';
    EXCEPTION WHEN foreign_key_violation THEN
        RAISE NOTICE 'OK D06 — внешний ключ (23503)';
    END;

    -- D07. UNIQUE защищает также прямую вставку.
    BEGIN
        INSERT INTO messaging.dialogs (user_low_id, user_high_id)
        VALUES (LEAST(v_a,v_b), GREATEST(v_a,v_b));
        RAISE EXCEPTION 'D07: прямой INSERT разрешил дубликат';
    EXCEPTION WHEN unique_violation THEN
        RAISE NOTICE 'OK D07 — уникальность (23505)';
    END;

    -- D08. CHECK запрещает прямую вставку пары в обратном порядке.
    BEGIN
        INSERT INTO messaging.dialogs (user_low_id, user_high_id)
        VALUES (GREATEST(v_a,v_b), LEAST(v_a,v_b));
        RAISE EXCEPTION 'D08: прямой INSERT разрешил обратную пару';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK D08 — канонический порядок (23514)';
    END;

    -- D09. CHECK запрещает прямую вставку одинаковых участников.
    BEGIN
        INSERT INTO messaging.dialogs (user_low_id, user_high_id)
        VALUES (v_a, v_a);
        RAISE EXCEPTION 'D09: прямой INSERT разрешил диалог с собой';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK D09 — различные участники (23514)';
    END;

    -- D10. Оба участника видят друг друга в списке.
    IF NOT EXISTS (SELECT 1 FROM messaging.list_dialogs(v_a) AS d
                   WHERE d.dialog_id = v_ab AND d.other_user_id = v_b
                     AND d.first_name = 'Анна' AND d.last_name = 'Тестова')
       OR NOT EXISTS (SELECT 1 FROM messaging.list_dialogs(v_b) AS d
                      WHERE d.dialog_id = v_ab AND d.other_user_id = v_a) THEN
        RAISE EXCEPTION 'D10: участники получили некорректный список';
    END IF;
    RAISE NOTICE 'OK D10 — список диалогов участников';

    -- D11. Посторонний пользователь не видит чужой диалог.
    IF EXISTS (SELECT 1 FROM messaging.list_dialogs(v_c) AS d
               WHERE d.dialog_id = v_ab) OR
       EXISTS (SELECT 1 FROM messaging.list_dialogs(v_d)) THEN
        RAISE EXCEPTION 'D11: чужой диалог виден в списке';
    END IF;
    RAISE NOTICE 'OK D11 — чужие диалоги скрыты';

    -- D12. Проверка участия через общий интерфейс.
    IF messaging.is_dialog_member(v_ab, v_a) IS DISTINCT FROM TRUE
       OR messaging.is_dialog_member(v_ab, v_b) IS DISTINCT FROM TRUE
       OR messaging.is_dialog_member(v_ab, v_c) IS DISTINCT FROM FALSE
       OR messaging.is_dialog_member(v_ab, NULL) IS DISTINCT FROM FALSE
       OR messaging.is_dialog_member(v_missing, v_a) IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'D12: проверка участия работает неверно';
    END IF;
    RAISE NOTICE 'OK D12 — проверка участия';

    -- D13. Другой диалог и стабильный порядок при совпадении времени.
    v_ac := messaging.get_or_create_dialog(v_a, v_c);
    SELECT array_agg(d.dialog_id ORDER BY d.ordinality) INTO v_ids
    FROM messaging.list_dialogs(v_a) WITH ORDINALITY AS d;
    IF v_ac IS NULL OR v_ids IS DISTINCT FROM ARRAY[v_ac, v_ab] THEN
        RAISE EXCEPTION 'D13: неверный состав или порядок списка: %', v_ids;
    END IF;
    RAISE NOTICE 'OK D13 — сортировка списка по времени и ID';

    -- D14. Пустой список при NULL и сохранность исходного диалога.
    IF EXISTS (SELECT 1 FROM messaging.list_dialogs(NULL)) OR
       NOT EXISTS (SELECT 1 FROM messaging.dialogs WHERE id = v_ab) THEN
        RAISE EXCEPTION 'D14: неверный результат';
    END IF;
    RAISE NOTICE 'OK D14 — пустой список и сохранность данных';

    RAISE NOTICE 'R3: все 14 проверок диалогов прошли успешно';
END;
$$;

ROLLBACK;
