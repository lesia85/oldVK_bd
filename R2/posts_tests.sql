-- OldVK: R2 — автоматические тесты публикаций.
-- Запускать целиком после 01_posts.sql и posts_operations.sql.
-- Не требует конкретных ID или демо-данных R1.
-- Ожидаемые ошибки перехватываются. При неожиданной ошибке тест останавливается.
-- В конце транзакция откатывается; значения identity могут быть пропущены.

BEGIN;

DO $$
DECLARE
    v_author BIGINT;
    v_viewer BIGINT;
    v_empty_user BIGINT;
    v_p1 BIGINT;
    v_p2 BIGINT;
    v_p3 BIGINT;
    v_missing BIGINT := -1;
    v_wall BIGINT[];
    v_before content.posts%ROWTYPE;
    v_after content.posts%ROWTYPE;
    v_suffix TEXT := txid_current()::TEXT;
BEGIN
    v_author := auth.register_user(
        'r2.posts.a.' || v_suffix || '@example.invalid',
        'test_hash_a', 'Иван', 'Тестов'
    );
    v_viewer := auth.register_user(
        'r2.posts.b.' || v_suffix || '@example.invalid',
        'test_hash_b', 'Анна', 'Тестова'
    );
    v_empty_user := auth.register_user(
        'r2.posts.c.' || v_suffix || '@example.invalid',
        'test_hash_c', 'Павел', 'Тестов'
    );

    IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_missing)
       OR EXISTS (SELECT 1 FROM content.posts WHERE id = v_missing) THEN
        RAISE EXCEPTION 'Тест требует отсутствия фиктивного ID -1';
    END IF;

    -- P01. FR-10: создание публикации с правильным автором.
    v_p1 := content.create_post(v_author, 'Первая публикация');
    SELECT * INTO v_before FROM content.posts WHERE id = v_p1;
    IF NOT FOUND OR v_before.author_id IS DISTINCT FROM v_author
       OR v_before.body IS DISTINCT FROM 'Первая публикация'
       OR v_before.created_at IS NULL
       OR v_before.updated_at IS DISTINCT FROM v_before.created_at THEN
        RAISE EXCEPTION 'P01: публикация создана некорректно';
    END IF;
    RAISE NOTICE 'OK P01 — создание публикации';

    -- P02. FR-12: только публикации владельца стены и стабильная сортировка.
    -- CURRENT_TIMESTAMP одинаков внутри транзакции: проверяется сортировка по ID.
    v_p2 := content.create_post(v_author, 'Вторая публикация');
    v_p3 := content.create_post(v_viewer, 'Публикация другого пользователя');
    SELECT array_agg(w.id ORDER BY w.ordinality) INTO v_wall
    FROM content.get_wall(v_author) WITH ORDINALITY AS w;
    IF v_wall IS DISTINCT FROM ARRAY[v_p2, v_p1] THEN
        RAISE EXCEPTION 'P02: неверный состав или порядок стены: %', v_wall;
    END IF;
    RAISE NOTICE 'OK P02 — состав стены и порядок при одинаковом времени';

    -- P03. FR-12: сортировка по времени важнее сортировки по ID.
    UPDATE content.posts
    SET created_at = created_at - INTERVAL '1 day'
    WHERE id = v_p2;
    SELECT array_agg(w.id ORDER BY w.ordinality) INTO v_wall
    FROM content.get_wall(v_author) WITH ORDINALITY AS w;
    IF v_wall IS DISTINCT FROM ARRAY[v_p1, v_p2] THEN
        RAISE EXCEPTION 'P03: неверная сортировка по времени';
    END IF;
    RAISE NOTICE 'OK P03 — новые публикации сверху';

    -- P04. FR-12: пустая стена.
    IF EXISTS (SELECT 1 FROM content.get_wall(v_empty_user)) THEN
        RAISE EXCEPTION 'P04: стена должна быть пустой';
    END IF;
    RAISE NOTICE 'OK P04 — пустая стена';

    -- P05. FR-11: автор редактирует свою запись.
    IF content.update_post(v_author, v_p1, 'Новый текст') IS DISTINCT FROM v_p1 THEN
        RAISE EXCEPTION 'P05: функция вернула неверный ID';
    END IF;
    SELECT * INTO v_after FROM content.posts WHERE id = v_p1;
    IF NOT FOUND OR v_after.body IS DISTINCT FROM 'Новый текст'
       OR v_after.author_id IS DISTINCT FROM v_before.author_id
       OR v_after.created_at IS DISTINCT FROM v_before.created_at
       OR v_after.updated_at < v_before.updated_at THEN
        RAISE EXCEPTION 'P05: редактирование выполнено некорректно';
    END IF;
    RAISE NOTICE 'OK P05 — редактирование автором';

    -- P06. R2-BR-03: редактирование чужой записи запрещено.
    BEGIN
        PERFORM content.update_post(v_viewer, v_p1, 'Чужое изменение');
        RAISE EXCEPTION 'P06: чужое редактирование разрешено';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'OK P06 — запрет чужого редактирования (42501)';
    END;

    -- P07. R2-BR-03: удаление чужой записи запрещено.
    BEGIN
        PERFORM content.delete_post(v_viewer, v_p1);
        RAISE EXCEPTION 'P07: чужое удаление разрешено';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'OK P07 — запрет чужого удаления (42501)';
    END;

    -- P08. R2-BR-02: пустой текст.
    BEGIN
        PERFORM content.create_post(v_author, '');
        RAISE EXCEPTION 'P08: пустая публикация разрешена';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK P08 — запрет пустого текста (23514)';
    END;

    -- P09. R2-BR-02: только пробельные символы при редактировании.
    BEGIN
        PERFORM content.update_post(v_author, v_p1, E' \t\n');
        RAISE EXCEPTION 'P09: пробельный текст разрешен';
    EXCEPTION WHEN check_violation THEN
        RAISE NOTICE 'OK P09 — запрет пробельного текста (23514)';
    END;

    -- P10. R2-BR-02: NULL в тексте публикации.
    BEGIN
        PERFORM content.create_post(v_author, NULL);
        RAISE EXCEPTION 'P10: NULL-текст разрешен';
    EXCEPTION WHEN not_null_violation THEN
        RAISE NOTICE 'OK P10 — обязательность текста (23502)';
    END;

    -- P11. R2-BR-01: FK не допускает несуществующего автора.
    BEGIN
        PERFORM content.create_post(v_missing, 'Некорректный автор');
        RAISE EXCEPTION 'P11: несуществующий автор разрешен';
    EXCEPTION WHEN foreign_key_violation THEN
        RAISE NOTICE 'OK P11 — внешний ключ автора (23503)';
    END;

    -- P12. Проверка отсутствующей публикации.
    BEGIN
        PERFORM content.update_post(v_author, v_missing, 'Новый текст');
        RAISE EXCEPTION 'P12: отсутствующая публикация изменена';
    EXCEPTION WHEN no_data_found THEN
        RAISE NOTICE 'OK P12 — публикация не найдена (P0002)';
    END;

    -- P13. NULL вместо действующего пользователя не обходит проверку.
    BEGIN
        PERFORM content.delete_post(NULL, v_p1);
        RAISE EXCEPTION 'P13: удаление без автора разрешено';
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE NOTICE 'OK P13 — запрет удаления без автора (42501)';
    END;

    -- P14. После ошибочных операций запись сохранилась без изменения.
    IF NOT EXISTS (
        SELECT 1 FROM content.posts p
        WHERE p.id = v_p1 AND p.body = v_after.body
          AND p.author_id = v_after.author_id
          AND p.created_at = v_after.created_at
          AND p.updated_at = v_after.updated_at
    ) THEN
        RAISE EXCEPTION 'P14: данные изменились после отказа';
    END IF;
    RAISE NOTICE 'OK P14 — сохранность после ошибочных операций';

    -- P15. FR-11: автор удаляет свою публикацию.
    IF content.delete_post(v_author, v_p1) IS DISTINCT FROM v_p1 THEN
        RAISE EXCEPTION 'P15: неверный результат удаления';
    END IF;
    IF EXISTS (SELECT 1 FROM content.posts WHERE id = v_p1)
       OR EXISTS (SELECT 1 FROM content.get_wall(v_author) WHERE id = v_p1)
       OR NOT EXISTS (SELECT 1 FROM content.posts WHERE id = v_p2)
       OR NOT EXISTS (SELECT 1 FROM content.posts WHERE id = v_p3) THEN
        RAISE EXCEPTION 'P15: удалена неверная публикация';
    END IF;
    RAISE NOTICE 'OK P15 — удаление своей публикации';

    RAISE NOTICE 'R2: все 15 проверок публикаций прошли успешно';
END;
$$;

ROLLBACK;
