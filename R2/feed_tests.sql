-- OldVK: R2 — автоматические тесты ленты друзей (FR-15).
-- Запускать после:
-- 1. 01_posts.sql
-- 2. posts_operations.sql
-- 3. 03_feed.sql
-- Требуются таблицы R1: auth.users, social.friendships.
-- Требуется функция auth.register_user.
-- Все тестовые изменения отменяются через ROLLBACK.

BEGIN;

DO $$
DECLARE
    v_user BIGINT;
    v_friend1 BIGINT;
    v_friend2 BIGINT;
    v_stranger BIGINT;

    v_post1 BIGINT;
    v_post2 BIGINT;
    v_post3 BIGINT;
    v_post4 BIGINT;
    v_own_post BIGINT;
    v_stranger_post BIGINT;

    v_feed BIGINT[];
    v_empty_user BIGINT;
    v_suffix TEXT := txid_current()::TEXT;
BEGIN
    -- Создание независимых тестовых пользователей.
    v_user := auth.register_user(
        'r2.feed.user.' || v_suffix || '@example.invalid',
        'test_hash', 'Тест', 'Пользователь'
    );

    v_friend1 := auth.register_user(
        'r2.feed.friend1.' || v_suffix || '@example.invalid',
        'test_hash', 'Друг', 'Первый'
    );

    v_friend2 := auth.register_user(
        'r2.feed.friend2.' || v_suffix || '@example.invalid',
        'test_hash', 'Друг', 'Второй'
    );

    v_stranger := auth.register_user(
        'r2.feed.stranger.' || v_suffix || '@example.invalid',
        'test_hash', 'Посторонний', 'Пользователь'
    );

    v_empty_user := auth.register_user(
        'r2.feed.empty.' || v_suffix || '@example.invalid',
        'test_hash', 'Пустой', 'Пользователь'
    );

    -- Создание дружеских связей.
    INSERT INTO social.friendships (user_low_id, user_high_id)
    VALUES
        (LEAST(v_user, v_friend1), GREATEST(v_user, v_friend1)),
        (LEAST(v_user, v_friend2), GREATEST(v_user, v_friend2));

    -- Создание публикаций.
    v_post1 := content.create_post(v_friend1, 'Публикация первого друга');
    v_post2 := content.create_post(v_friend2, 'Публикация второго друга');
    v_post3 := content.create_post(v_user, 'Собственная публикация');
    v_post4 := content.create_post(v_friend1, 'Более ранняя публикация');
    v_own_post := v_post3;
    v_stranger_post := content.create_post(
        v_stranger, 'Публикация постороннего'
    );

    -- P01. В ленте есть публикации обоих друзей.
    IF NOT EXISTS (
        SELECT 1 FROM content.get_friends_feed(v_user)
        WHERE id = v_post1
    ) OR NOT EXISTS (
        SELECT 1 FROM content.get_friends_feed(v_user)
        WHERE id = v_post2
    ) THEN
        RAISE EXCEPTION 'P01: публикации друзей отсутствуют в ленте';
    END IF;

    RAISE NOTICE 'OK P01 — публикации обоих друзей';

    -- P02. Собственные публикации не попадают в ленту.
    IF EXISTS (
        SELECT 1 FROM content.get_friends_feed(v_user)
        WHERE id = v_own_post
    ) THEN
        RAISE EXCEPTION 'P02: собственная публикация попала в ленту';
    END IF;

    RAISE NOTICE 'OK P02 — собственные публикации исключены';

    -- P03. Публикации посторонних пользователей не попадают в ленту.
    IF EXISTS (
        SELECT 1 FROM content.get_friends_feed(v_user)
        WHERE id = v_stranger_post
    ) THEN
        RAISE EXCEPTION 'P03: публикация постороннего попала в ленту';
    END IF;

    RAISE NOTICE 'OK P03 — публикации посторонних исключены';

    -- P04. Новые публикации располагаются выше старых.
    UPDATE content.posts
    SET created_at = created_at - INTERVAL '1 day'
    WHERE id = v_post4;

    SELECT array_agg(f.id ORDER BY f.ordinality)
    INTO v_feed
    FROM content.get_friends_feed(v_user)
        WITH ORDINALITY AS f;

    IF array_position(v_feed, v_post1) IS NULL
       OR array_position(v_feed, v_post4) IS NULL
       OR array_position(v_feed, v_post1)
          >= array_position(v_feed, v_post4) THEN
        RAISE EXCEPTION 'P04: неверная сортировка по времени';
    END IF;

    RAISE NOTICE 'OK P04 — сортировка по времени';

    -- P05. При одинаковом времени публикации сортируются по ID DESC.
    UPDATE content.posts
    SET created_at = TIMESTAMPTZ '2026-01-01 12:00:00+00'
    WHERE id IN (v_post1, v_post2);

    SELECT array_agg(f.id ORDER BY f.ordinality)
    INTO v_feed
    FROM content.get_friends_feed(v_user)
        WITH ORDINALITY AS f;

    IF array_position(v_feed, v_post1) IS NULL
       OR array_position(v_feed, v_post2) IS NULL
       OR array_position(v_feed, GREATEST(v_post1, v_post2))
          >= array_position(v_feed, LEAST(v_post1, v_post2)) THEN
        RAISE EXCEPTION 'P05: неверная сортировка при одинаковом времени';
    END IF;

    RAISE NOTICE 'OK P05 — стабильная сортировка по ID';

    -- P06. Пользователь без друзей получает пустую ленту.
    IF EXISTS (
        SELECT 1 FROM content.get_friends_feed(v_empty_user)
    ) THEN
        RAISE EXCEPTION 'P06: лента пользователя без друзей не пуста';
    END IF;

    RAISE NOTICE 'OK P06 — пустая лента без друзей';

    -- P07. NULL вместо ID пользователя возвращает пустую ленту.
    IF EXISTS (
        SELECT 1 FROM content.get_friends_feed(NULL)
    ) THEN
        RAISE EXCEPTION 'P07: для NULL пользователя получена лента';
    END IF;

    RAISE NOTICE 'OK P07 — обработка NULL пользователя';

    RAISE NOTICE 'R2: все 7 проверок ленты друзей прошли успешно';
END;
$$;

ROLLBACK;