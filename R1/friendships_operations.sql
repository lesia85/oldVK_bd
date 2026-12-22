-- oldvk R1 - бизнес-операции для заявок в друзья и дружбы (FR-06 - FR-09)
-- запускать после 01_users_profiles.sql и 02_friendships.sql, повторный запуск безопасен

BEGIN;

-- FR-06, отправка заявки в друзья (правила R1-BR-03 и R1-BR-04)
CREATE OR REPLACE FUNCTION social.send_friend_request(
    p_sender_id BIGINT,
    p_receiver_id BIGINT
)
RETURNS TABLE (
    id BIGINT,
    sender_id BIGINT,
    receiver_id BIGINT,
    status VARCHAR(20),
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_low_id BIGINT;
    v_high_id BIGINT;
BEGIN
    -- проверка обязательных аргументов, без них пару пользователей не определить
    IF p_sender_id IS NULL OR p_receiver_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан отправитель или получатель заявки'
            USING ERRCODE = '22004';
    END IF;

    -- R1-BR-03, запрет отправки заявки самому себе
    IF p_sender_id = p_receiver_id THEN
        RAISE EXCEPTION
            'Нельзя отправить заявку в друзья самому себе'
            USING ERRCODE = '22023';
    END IF;

    -- проверка существования обоих пользователей в auth.users до вставки,
    -- чтобы вернуть понятную ошибку вместо системной ошибки внешнего ключа
    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_sender_id) THEN
        RAISE EXCEPTION
            'Отправитель заявки не найден'
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_receiver_id) THEN
        RAISE EXCEPTION
            'Получатель заявки не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- LEAST и GREATEST приводят пару к каноническому виду (меньший id, больший id),
    -- чтобы поиск в social.friendships и по активным заявкам не зависел от порядка аргументов
    v_low_id := LEAST(p_sender_id, p_receiver_id);
    v_high_id := GREATEST(p_sender_id, p_receiver_id);

    -- проверка, что пользователи еще не состоят в друзьях
    IF EXISTS (
        SELECT 1
        FROM social.friendships AS f
        WHERE f.user_low_id = v_low_id
          AND f.user_high_id = v_high_id
    ) THEN
        RAISE EXCEPTION
            'Пользователи уже являются друзьями'
            USING ERRCODE = '23505';
    END IF;

    -- R1-BR-04, проверка отсутствия активной заявки в любую сторону;
    -- при параллельной отправке дополнительную защиту дает уникальный индекс uq_friend_requests_active_pair
    IF EXISTS (
        SELECT 1
        FROM social.friend_requests AS fr
        WHERE LEAST(fr.sender_id, fr.receiver_id) = v_low_id
          AND GREATEST(fr.sender_id, fr.receiver_id) = v_high_id
          AND fr.status = 'pending'
    ) THEN
        RAISE EXCEPTION
            'Активная заявка между этими пользователями уже существует'
            USING ERRCODE = '23505';
    END IF;

    -- создание новой заявки со статусом по умолчанию pending и возврат созданной строки
    RETURN QUERY
    INSERT INTO social.friend_requests AS fr (
        sender_id,
        receiver_id
    )
    VALUES (
        p_sender_id,
        p_receiver_id
    )
    RETURNING
        fr.id,
        fr.sender_id,
        fr.receiver_id,
        fr.status,
        fr.created_at;
END;
$$;

-- FR-07, принятие или отклонение заявки в друзья (правила R1-BR-05, R1-BR-06, R1-BR-07, R1-BR-08)
CREATE OR REPLACE FUNCTION social.respond_friend_request(
    p_request_id BIGINT,
    p_actor_id BIGINT,
    p_accept BOOLEAN
)
RETURNS TABLE (
    id BIGINT,
    sender_id BIGINT,
    receiver_id BIGINT,
    status VARCHAR(20),
    responded_at TIMESTAMPTZ
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_req social.friend_requests%ROWTYPE;
    v_new_status VARCHAR(20);
BEGIN
    IF p_request_id IS NULL OR p_actor_id IS NULL OR p_accept IS NULL THEN
        RAISE EXCEPTION
            'Не указаны обязательные параметры ответа на заявку'
            USING ERRCODE = '22004';
    END IF;

    -- SELECT ... FOR UPDATE блокирует строку заявки до конца транзакции,
    -- чтобы две параллельные сессии не смогли одновременно принять и отклонить одну заявку
    SELECT fr.*
    INTO v_req
    FROM social.friend_requests AS fr
    WHERE fr.id = p_request_id
    FOR UPDATE;

    -- переменная FOUND в plpgsql равна false, если предыдущий SELECT не нашел ни одной строки
    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Заявка в друзья не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- R1-BR-06, принять или отклонить заявку может только ее получатель
    IF v_req.receiver_id <> p_actor_id THEN
        RAISE EXCEPTION
            'Ответить на заявку может только ее получатель'
            USING ERRCODE = '42501';
    END IF;

    -- R1-BR-05, менять статус разрешено только у ожидающей заявки
    IF v_req.status <> 'pending' THEN
        RAISE EXCEPTION
            'Заявка уже обработана и не ожидает ответа'
            USING ERRCODE = '22023';
    END IF;

    v_new_status := CASE
        WHEN p_accept THEN 'accepted'
        ELSE 'rejected'
    END;

    -- R1-BR-08, обновление статуса заявки и создание дружбы выполняются в одной транзакции функции,
    -- при любой ошибке оба изменения откатятся целиком
    UPDATE social.friend_requests AS fr
    SET
        status = v_new_status,
        responded_at = CURRENT_TIMESTAMP
    WHERE fr.id = p_request_id
    RETURNING fr.*
    INTO v_req;

    IF p_accept THEN
        -- R1-BR-07, меньший id записывается в user_low_id, больший в user_high_id,
        -- поэтому дружеская связь хранится один раз и не дублируется
        INSERT INTO social.friendships (
            user_low_id,
            user_high_id
        )
        VALUES (
            LEAST(v_req.sender_id, v_req.receiver_id),
            GREATEST(v_req.sender_id, v_req.receiver_id)
        );
    END IF;

    RETURN QUERY
    SELECT
        v_req.id,
        v_req.sender_id,
        v_req.receiver_id,
        v_req.status,
        v_req.responded_at;
END;
$$;

-- FR-06, отмена своей ожидающей заявки отправителем (правило R1-BR-05)
CREATE OR REPLACE FUNCTION social.cancel_friend_request(
    p_request_id BIGINT,
    p_actor_id BIGINT
)
RETURNS TABLE (
    id BIGINT,
    sender_id BIGINT,
    receiver_id BIGINT,
    status VARCHAR(20),
    responded_at TIMESTAMPTZ
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_req social.friend_requests%ROWTYPE;
BEGIN
    IF p_request_id IS NULL OR p_actor_id IS NULL THEN
        RAISE EXCEPTION
            'Не указаны параметры отмены заявки'
            USING ERRCODE = '22004';
    END IF;

    -- блокировка строки заявки до завершения транзакции защищает от гонки с принятием заявки
    SELECT fr.*
    INTO v_req
    FROM social.friend_requests AS fr
    WHERE fr.id = p_request_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Заявка в друзья не найдена'
            USING ERRCODE = 'P0002';
    END IF;

    -- отменить заявку может только ее отправитель
    IF v_req.sender_id <> p_actor_id THEN
        RAISE EXCEPTION
            'Отменить заявку может только ее отправитель'
            USING ERRCODE = '42501';
    END IF;

    -- R1-BR-05, отменить можно только ожидающую заявку
    IF v_req.status <> 'pending' THEN
        RAISE EXCEPTION
            'Отменить можно только ожидающую заявку'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    UPDATE social.friend_requests AS fr
    SET
        status = 'cancelled',
        responded_at = CURRENT_TIMESTAMP
    WHERE fr.id = p_request_id
    RETURNING
        fr.id,
        fr.sender_id,
        fr.receiver_id,
        fr.status,
        fr.responded_at;
END;
$$;

-- FR-08, просмотр списка друзей пользователя
CREATE OR REPLACE FUNCTION social.list_friends(
    p_user_id BIGINT
)
RETURNS TABLE (
    friend_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    city VARCHAR(100),
    about TEXT,
    friends_since TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF p_user_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь для просмотра списка друзей'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_user_id) THEN
        RAISE EXCEPTION
            'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- UNION ALL объединяет две ветки поиска - когда пользователь записан слева (по первичному ключу)
    -- и когда записан справа (по индексу ix_friendships_user_high_id), без дубликатов
    RETURN QUERY
    SELECT
        p.user_id AS friend_id,
        p.first_name,
        p.last_name,
        p.city,
        p.about,
        links.created_at AS friends_since
    FROM (
        SELECT
            f.user_high_id AS friend_id,
            f.created_at
        FROM social.friendships AS f
        WHERE f.user_low_id = p_user_id

        UNION ALL

        SELECT
            f.user_low_id AS friend_id,
            f.created_at
        FROM social.friendships AS f
        WHERE f.user_high_id = p_user_id
    ) AS links
    JOIN social.profiles AS p
        ON p.user_id = links.friend_id
    ORDER BY
        p.last_name,
        p.first_name,
        p.user_id;
END;
$$;

-- FR-06, FR-07, просмотр активных входящих и исходящих заявок пользователя
CREATE OR REPLACE FUNCTION social.list_friend_requests(
    p_user_id BIGINT
)
RETURNS TABLE (
    request_id BIGINT,
    direction VARCHAR(10),
    other_user_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    city VARCHAR(100),
    created_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    IF p_user_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь для просмотра заявок'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_user_id) THEN
        RAISE EXCEPTION
            'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- две ветки UNION ALL задействуют отдельные индексы по receiver_id и sender_id
    RETURN QUERY
    SELECT
        reqs.request_id,
        reqs.direction,
        p.user_id AS other_user_id,
        p.first_name,
        p.last_name,
        p.city,
        reqs.created_at
    FROM (
        SELECT
            fr.id AS request_id,
            'incoming'::VARCHAR(10) AS direction,
            fr.sender_id AS other_user_id,
            fr.created_at
        FROM social.friend_requests AS fr
        WHERE fr.receiver_id = p_user_id
          AND fr.status = 'pending'

        UNION ALL

        SELECT
            fr.id AS request_id,
            'outgoing'::VARCHAR(10) AS direction,
            fr.receiver_id AS other_user_id,
            fr.created_at
        FROM social.friend_requests AS fr
        WHERE fr.sender_id = p_user_id
          AND fr.status = 'pending'
    ) AS reqs
    JOIN social.profiles AS p
        ON p.user_id = reqs.other_user_id
    ORDER BY
        reqs.created_at DESC,
        reqs.request_id DESC;
END;
$$;

-- FR-09, удаление пользователя из друзей (правило R1-BR-09)
CREATE OR REPLACE FUNCTION social.remove_friend(
    p_actor_id BIGINT,
    p_friend_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_actor_id IS NULL OR p_friend_id IS NULL THEN
        RAISE EXCEPTION
            'Не указаны участники для удаления из друзей'
            USING ERRCODE = '22004';
    END IF;

    -- защита от бессмысленной попытки удалить из друзей самого себя
    IF p_actor_id = p_friend_id THEN
        RAISE EXCEPTION
            'Нельзя удалить из друзей самого себя'
            USING ERRCODE = '22023';
    END IF;

    -- R1-BR-09, удаление выполняется по канонической паре с участием p_actor_id,
    -- поэтому сторонний пользователь не может удалить чужую дружбу
    DELETE FROM social.friendships AS f
    WHERE f.user_low_id = LEAST(p_actor_id, p_friend_id)
      AND f.user_high_id = GREATEST(p_actor_id, p_friend_id);

    -- если ни одна строка не удалена, значит дружеской связи между этими пользователями нет
    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Дружеская связь не найдена или нет прав на ее удаление'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN TRUE;
END;
$$;

COMMIT;
