-- OldVK: R3 — операции со статусами прочтения (FR-20, FR-21).
-- Выполнять после 01_dialogs.sql, 02_messages.sql
-- и dialogs_operations.sql.

BEGIN;

-- FR-20. Отметить входящие сообщения диалога как прочитанные.
-- Повторный вызов не изменяет ранее установленный read_at.
CREATE OR REPLACE FUNCTION messaging.mark_dialog_as_read(
    p_actor_id BIGINT,
    p_dialog_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_count BIGINT;
BEGIN
    IF p_actor_id IS NULL OR p_dialog_id IS NULL THEN
        RAISE EXCEPTION 'Необходимо указать пользователя и диалог'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM auth.users WHERE id = p_actor_id
    ) THEN
        RAISE EXCEPTION 'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM 1
    FROM messaging.dialogs
    WHERE id = p_dialog_id
    FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Диалог не найден'
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT messaging.is_dialog_member(p_dialog_id, p_actor_id) THEN
        RAISE EXCEPTION 'Пользователь не является участником диалога'
            USING ERRCODE = '42501';
    END IF;

    UPDATE messaging.messages
    SET read_at = CURRENT_TIMESTAMP
    WHERE dialog_id = p_dialog_id
      AND sender_id <> p_actor_id
      AND read_at IS NULL;

    GET DIAGNOSTICS v_count = ROW_COUNT;

    RETURN v_count;
END;
$$;


-- FR-21. Подсчитать все непрочитанные входящие сообщения пользователя.
CREATE OR REPLACE FUNCTION messaging.get_unread_messages_count(
    p_actor_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_count BIGINT;
BEGIN
    IF p_actor_id IS NULL THEN
        RAISE EXCEPTION 'Необходимо указать пользователя'
            USING ERRCODE = '22004';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM auth.users WHERE id = p_actor_id
    ) THEN
        RAISE EXCEPTION 'Пользователь не найден'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT COUNT(*)
    INTO v_count
    FROM messaging.messages AS m
    JOIN messaging.dialogs AS d
      ON d.id = m.dialog_id
    WHERE (d.user_low_id = p_actor_id OR d.user_high_id = p_actor_id)
      AND m.sender_id <> p_actor_id
      AND m.read_at IS NULL;

    RETURN v_count;
END;
$$;

COMMIT;