-- oldvk R3 - бизнес-операции для сообщений личных диалогов (FR-17, FR-19)
-- запускать после R3/02_messages.sql и R3/dialogs_operations.sql, повторный запуск безопасен
-- идентификатор действующего пользователя передается доверенным вызывающим кодом

BEGIN;

-- FR-17, отправка сообщения в личный диалог (правила R3-BR-03, R3-BR-04)
-- возвращает id созданного сообщения, новое сообщение всегда непрочитанное (read_at пустой)
CREATE OR REPLACE FUNCTION messaging.send_message(
    p_actor_id BIGINT,
    p_dialog_id BIGINT,
    p_body TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_message_id BIGINT;
BEGIN
    -- проверка обязательных аргументов, без них сообщение не к чему привязать
    IF p_actor_id IS NULL OR p_dialog_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан отправитель или диалог'
            USING ERRCODE = '22004';
    END IF;

    -- R3-BR-04, пустой текст и текст из одних пробельных символов не допускаются,
    -- проверка до вставки возвращает понятную ошибку вместо системной ошибки CHECK
    IF p_body IS NULL OR p_body !~ '[^[:space:]]' THEN
        RAISE EXCEPTION
            'Текст сообщения не должен быть пустым'
            USING ERRCODE = '22023';
    END IF;

    -- отправитель должен быть существующим пользователем
    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_actor_id) THEN
        RAISE EXCEPTION
            'Отправитель не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- FOR SHARE блокирует строку диалога до конца транзакции и не мешает другим отправкам в этот диалог,
    -- но заставляет параллельное удаление диалога подождать, поэтому сообщение не попадет в удаляемый диалог
    PERFORM 1
    FROM messaging.dialogs AS d
    WHERE d.id = p_dialog_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Диалог не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- R3-BR-03, отправить сообщение может только участник диалога,
    -- проверка участия берется из общего интерфейса блока диалогов
    IF NOT messaging.is_dialog_member(p_dialog_id, p_actor_id) THEN
        RAISE EXCEPTION
            'Отправитель не является участником диалога'
            USING ERRCODE = '42501';
    END IF;

    -- read_at не указывается, поэтому сообщение сохраняется непрочитанным для получателя
    INSERT INTO messaging.messages (dialog_id, sender_id, body)
    VALUES (p_dialog_id, p_actor_id, p_body)
    RETURNING id INTO v_message_id;

    RETURN v_message_id;
END;
$$;

-- FR-19, просмотр истории сообщений диалога от старых к новым (правило R3-BR-05)
CREATE OR REPLACE FUNCTION messaging.list_dialog_messages(
    p_actor_id BIGINT,
    p_dialog_id BIGINT
)
RETURNS TABLE (
    message_id BIGINT,
    dialog_id BIGINT,
    sender_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    body TEXT,
    created_at TIMESTAMPTZ,
    read_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
AS $$
BEGIN
    -- проверка обязательных аргументов, без них нельзя понять, кто и какую историю запрашивает
    IF p_actor_id IS NULL OR p_dialog_id IS NULL THEN
        RAISE EXCEPTION
            'Не указан пользователь или диалог для просмотра истории'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users AS u WHERE u.id = p_actor_id) THEN
        RAISE EXCEPTION
            'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- для несуществующего диалога возвращается ошибка, а не пустой список,
    -- чтобы отсутствие диалога не выглядело как отсутствие сообщений
    IF NOT EXISTS (SELECT 1 FROM messaging.dialogs AS d WHERE d.id = p_dialog_id) THEN
        RAISE EXCEPTION
            'Диалог не найден'
            USING ERRCODE = 'P0002';
    END IF;

    -- R3-BR-05, историю сообщений диалога видят только его участники
    IF NOT messaging.is_dialog_member(p_dialog_id, p_actor_id) THEN
        RAISE EXCEPTION
            'Просматривать историю диалога могут только его участники'
            USING ERRCODE = '42501';
    END IF;

    -- имя и фамилия отправителя берутся из social.profiles, как в content.list_post_comments
    -- порядок created_at ASC, id ASC совпадает с индексом ix_messages_dialog_created_at
    RETURN QUERY
    SELECT
        m.id AS message_id,
        m.dialog_id,
        m.sender_id,
        pr.first_name,
        pr.last_name,
        m.body,
        m.created_at,
        m.read_at
    FROM messaging.messages AS m
    LEFT JOIN social.profiles AS pr
        ON pr.user_id = m.sender_id
    WHERE m.dialog_id = p_dialog_id
    ORDER BY
        m.created_at ASC,
        m.id ASC;
END;
$$;

COMMIT;
