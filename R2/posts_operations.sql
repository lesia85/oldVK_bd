-- OldVK: R2 — операции с публикациями (FR-10 — FR-12).
-- Выполнять после 01_posts.sql.
-- Идентификатор действующего пользователя передается доверенным вызывающим кодом.

BEGIN;

-- FR-10. Создание записи на собственной стене.
CREATE OR REPLACE FUNCTION content.create_post(
    p_actor_id BIGINT,
    p_body TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_post_id BIGINT;
BEGIN
    INSERT INTO content.posts (author_id, body)
    VALUES (p_actor_id, p_body)
    RETURNING id INTO v_post_id;

    RETURN v_post_id;
END;
$$;

-- FR-11. Редактирование собственной публикации.
CREATE OR REPLACE FUNCTION content.update_post(
    p_actor_id BIGINT,
    p_post_id BIGINT,
    p_body TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_author_id BIGINT;
BEGIN
    -- Блокировка строки сохраняет согласованность проверки и изменения.
    SELECT author_id INTO v_author_id
    FROM content.posts
    WHERE id = p_post_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    IF p_actor_id IS NULL OR p_actor_id IS DISTINCT FROM v_author_id THEN
        RAISE EXCEPTION 'Нельзя редактировать чужую публикацию'
            USING ERRCODE = '42501';
    END IF;

    UPDATE content.posts
    SET body = p_body,
        updated_at = GREATEST(clock_timestamp(), updated_at)
    WHERE id = p_post_id;

    RETURN p_post_id;
END;
$$;

-- FR-11. Удаление собственной публикации.
CREATE OR REPLACE FUNCTION content.delete_post(
    p_actor_id BIGINT,
    p_post_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_author_id BIGINT;
BEGIN
    SELECT author_id INTO v_author_id
    FROM content.posts
    WHERE id = p_post_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    IF p_actor_id IS NULL OR p_actor_id IS DISTINCT FROM v_author_id THEN
        RAISE EXCEPTION 'Нельзя удалять чужую публикацию'
            USING ERRCODE = '42501';
    END IF;

    -- Связанные комментарии и лайки будут удаляться по FK ON DELETE CASCADE
    -- после реализации соответствующих таблиц командой.
    DELETE FROM content.posts
    WHERE id = p_post_id;

    RETURN p_post_id;
END;
$$;

-- FR-12. Просмотр стены выбранного пользователя.
-- Просмотр не зависит от того, кто является автором запроса.
-- Если публикаций нет, возвращается пустой набор строк.
CREATE OR REPLACE FUNCTION content.get_wall(p_user_id BIGINT)
RETURNS TABLE (
    id BIGINT,
    author_id BIGINT,
    body TEXT,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
AS $$
    SELECT p.id, p.author_id, p.body, p.created_at, p.updated_at
    FROM content.posts AS p
    WHERE p.author_id = p_user_id
    ORDER BY p.created_at DESC, p.id DESC;
$$;

COMMIT;
