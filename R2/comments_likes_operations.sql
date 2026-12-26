-- oldvk R2 - бизнес-операции для комментариев и лайков публикаций (FR-13, FR-14)
-- запускать после R2/posts_operations.sql и R2/02_comments_likes.sql, повторный запуск безопасен
-- идентификатор действующего пользователя передается доверенным вызывающим кодом

BEGIN;

-- FR-13, добавление комментария к публикации (правила R2-BR-01, R2-BR-02, R2-BR-04)
CREATE OR REPLACE FUNCTION content.add_comment(
    p_actor_id BIGINT,
    p_post_id BIGINT,
    p_body TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_comment_id BIGINT;
BEGIN
    -- проверка обязательных аргументов, без них комментарий не к чему привязать
    IF p_actor_id IS NULL OR p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан автор комментария или публикация'
            USING ERRCODE = '22004';
    END IF;

    -- R2-BR-02, пустой текст и текст из одних пробельных символов не допускаются,
    -- проверка до вставки возвращает понятную ошибку вместо системной ошибки CHECK
    IF p_body IS NULL OR p_body !~ '[^[:space:]]' THEN
        RAISE EXCEPTION
            'Текст комментария не должен быть пустым'
            USING ERRCODE = '22023';
    END IF;

    -- R2-BR-01, автор комментария должен быть существующим пользователем
    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_actor_id) THEN
        RAISE EXCEPTION
            'Автор комментария не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- R2-BR-04, комментарий относится к существующей публикации
    -- FOR SHARE блокирует строку публикации до конца транзакции и не мешает другим комментариям и лайкам,
    -- но заставляет параллельное удаление публикации подождать, поэтому комментарий не попадет в удаляемую публикацию
    PERFORM 1
    FROM content.posts AS p
    WHERE p.id = p_post_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    INSERT INTO content.comments (post_id, author_id, body)
    VALUES (p_post_id, p_actor_id, p_body)
    RETURNING id INTO v_comment_id;

    RETURN v_comment_id;
END;
$$;

-- FR-13, удаление своего комментария (правило R2-BR-04)
CREATE OR REPLACE FUNCTION content.delete_comment(
    p_actor_id BIGINT,
    p_comment_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_author_id BIGINT;
BEGIN
    IF p_actor_id IS NULL OR p_comment_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь или комментарий для удаления'
            USING ERRCODE = '22004';
    END IF;

    -- FOR UPDATE блокирует строку комментария до конца транзакции,
    -- чтобы проверка авторства и удаление не разошлись с параллельным удалением этого же комментария
    SELECT c.author_id INTO v_author_id
    FROM content.comments AS c
    WHERE c.id = p_comment_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Комментарий не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- R2-BR-04, удалить комментарий может только его автор
    IF v_author_id <> p_actor_id THEN
        RAISE EXCEPTION
            'Удалить комментарий может только его автор'
            USING ERRCODE = '42501';
    END IF;

    DELETE FROM content.comments AS c
    WHERE c.id = p_comment_id;

    RETURN p_comment_id;
END;
$$;

-- FR-13, просмотр комментариев публикации от старых к новым
CREATE OR REPLACE FUNCTION content.list_post_comments(
    p_post_id BIGINT
)
RETURNS TABLE (
    comment_id BIGINT,
    post_id BIGINT,
    author_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    body TEXT,
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указана публикация для просмотра комментариев'
            USING ERRCODE = '22004';
    END IF;

    -- для несуществующей публикации возвращается ошибка, а не пустой список,
    -- чтобы отсутствие публикации не выглядело как отсутствие комментариев
    IF NOT EXISTS (SELECT 1 FROM content.posts AS p WHERE p.id = p_post_id) THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- имя и фамилия автора берутся из social.profiles, как в social.list_friends
    -- порядок created_at ASC, id ASC совпадает с индексом ix_comments_post_created_at
    RETURN QUERY
    SELECT
        c.id AS comment_id,
        c.post_id,
        c.author_id,
        pr.first_name,
        pr.last_name,
        c.body,
        c.created_at
    FROM content.comments AS c
    LEFT JOIN social.profiles AS pr
        ON pr.user_id = c.author_id
    WHERE c.post_id = p_post_id
    ORDER BY
        c.created_at ASC,
        c.id ASC;
END;
$$;

-- FR-14, постановка лайка публикации (правило R2-BR-05)
-- возвращает TRUE, если лайк поставлен, повторный лайк отклоняется с ошибкой 23505
CREATE OR REPLACE FUNCTION content.like_post(
    p_actor_id BIGINT,
    p_post_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_actor_id IS NULL OR p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь или публикация для лайка'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_actor_id) THEN
        RAISE EXCEPTION
            'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- FOR SHARE удерживает публикацию до конца транзакции,
    -- чтобы параллельное удаление публикации не превратило вставку лайка в ошибку внешнего ключа
    PERFORM 1
    FROM content.posts AS p
    WHERE p.id = p_post_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- R2-BR-05, повторный лайк заранее отклоняется с понятным сообщением
    IF EXISTS (
        SELECT 1
        FROM content.post_likes AS l
        WHERE l.post_id = p_post_id
          AND l.user_id = p_actor_id
    ) THEN
        RAISE EXCEPTION
            'Пользователь уже поставил лайк этой публикации'
            USING ERRCODE = '23505';
    END IF;

    -- при одновременном лайке из двух сессий вторая вставка ждет первую
    -- и после ее фиксации нарушает первичный ключ pk_post_likes, поэтому дубликат не появится
    BEGIN
        INSERT INTO content.post_likes (post_id, user_id)
        VALUES (p_post_id, p_actor_id);
    EXCEPTION
        WHEN unique_violation THEN
            RAISE EXCEPTION
                'Пользователь уже поставил лайк этой публикации'
                USING ERRCODE = '23505';
    END;

    RETURN TRUE;
END;
$$;

-- FR-14, снятие своего лайка с публикации
-- возвращает TRUE, если лайк был снят, и FALSE, если лайка не было
CREATE OR REPLACE FUNCTION content.unlike_post(
    p_actor_id BIGINT,
    p_post_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_actor_id IS NULL OR p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь или публикация для снятия лайка'
            USING ERRCODE = '22004';
    END IF;

    -- FOR SHARE не дает параллельному удалению публикации убрать ее между проверкой и снятием лайка
    PERFORM 1
    FROM content.posts AS p
    WHERE p.id = p_post_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- удаляется только лайк действующего пользователя, чужой лайк снять нельзя
    DELETE FROM content.post_likes AS l
    WHERE l.post_id = p_post_id
      AND l.user_id = p_actor_id;

    -- FOUND равен false, если удалять было нечего
    RETURN FOUND;
END;
$$;

-- FR-14, подсчет лайков публикации
CREATE OR REPLACE FUNCTION content.get_post_likes_count(
    p_post_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_count BIGINT;
BEGIN
    IF p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указана публикация для подсчета лайков'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM content.posts AS p WHERE p.id = p_post_id) THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- первичный ключ pk_post_likes начинается с post_id, поэтому подсчет идет по нему
    SELECT COUNT(*) INTO v_count
    FROM content.post_likes AS l
    WHERE l.post_id = p_post_id;

    RETURN v_count;
END;
$$;

-- FR-14, список пользователей, которые поставили лайк публикации
CREATE OR REPLACE FUNCTION content.list_post_likes(
    p_post_id BIGINT
)
RETURNS TABLE (
    user_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF p_post_id IS NULL THEN
        RAISE EXCEPTION
            'Не указана публикация для просмотра лайков'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM content.posts AS p WHERE p.id = p_post_id) THEN
        RAISE EXCEPTION
            'Публикация не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY
    SELECT
        l.user_id,
        pr.first_name,
        pr.last_name,
        l.created_at
    FROM content.post_likes AS l
    LEFT JOIN social.profiles AS pr
        ON pr.user_id = l.user_id
    WHERE l.post_id = p_post_id
    ORDER BY
        l.created_at ASC,
        l.user_id ASC;
END;
$$;

COMMIT;
