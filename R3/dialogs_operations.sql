-- OldVK: R3 — операции с личными диалогами (FR-16, FR-18).
-- Выполнять после 01_dialogs.sql.
-- Идентификатор действующего пользователя поступает из доверенного контекста.

BEGIN;

-- FR-16. Создать новый диалог или вернуть уже существующий.
-- Пара приводится к виду (меньший ID, больший ID).
-- Ограничение UNIQUE защищает и от конкурентного создания.
CREATE OR REPLACE FUNCTION messaging.get_or_create_dialog(
    p_actor_id BIGINT,
    p_other_user_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_low BIGINT;
    v_high BIGINT;
    v_dialog_id BIGINT;
BEGIN
    IF p_actor_id IS NULL OR p_other_user_id IS NULL
       OR p_actor_id = p_other_user_id THEN
        RAISE EXCEPTION 'Для диалога нужны два разных пользователя'
            USING ERRCODE = '22023';
    END IF;

    v_low := LEAST(p_actor_id, p_other_user_id);
    v_high := GREATEST(p_actor_id, p_other_user_id);

    INSERT INTO messaging.dialogs (user_low_id, user_high_id)
    VALUES (v_low, v_high)
    ON CONFLICT ON CONSTRAINT uq_dialogs_pair DO NOTHING
    RETURNING id INTO v_dialog_id;

    IF v_dialog_id IS NULL THEN
        -- При READ COMMITTED отдельный SELECT видит строку,
        -- которую другая транзакция успела зафиксировать.
        SELECT d.id INTO v_dialog_id
        FROM messaging.dialogs AS d
        WHERE d.user_low_id = v_low
          AND d.user_high_id = v_high;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Диалог изменился конкурентно: повторите транзакцию'
                USING ERRCODE = '40001';
        END IF;
    END IF;

    RETURN v_dialog_id;
END;
$$;

-- Общая проверка участия для будущих операций сообщений и прочтения.
-- Для отсутствующего диалога или NULL возвращает FALSE.
CREATE OR REPLACE FUNCTION messaging.is_dialog_member(
    p_dialog_id BIGINT,
    p_user_id BIGINT
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM messaging.dialogs AS d
        WHERE d.id = p_dialog_id
          AND (d.user_low_id = p_user_id OR d.user_high_id = p_user_id)
    );
$$;

-- FR-18. Список личных диалогов действующего пользователя.
-- На этом этапе список сортируется по дате создания и идентификатору.
-- Данные последнего сообщения и счетчики добавляются после интеграции.
CREATE OR REPLACE FUNCTION messaging.list_dialogs(
    p_actor_id BIGINT
)
RETURNS TABLE (
    dialog_id BIGINT,
    other_user_id BIGINT,
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    created_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        d.id,
        CASE WHEN d.user_low_id = p_actor_id
             THEN d.user_high_id ELSE d.user_low_id END,
        p.first_name,
        p.last_name,
        d.created_at
    FROM messaging.dialogs AS d
    LEFT JOIN social.profiles AS p
        ON p.user_id = CASE WHEN d.user_low_id = p_actor_id
                            THEN d.user_high_id ELSE d.user_low_id END
    WHERE d.user_low_id = p_actor_id OR d.user_high_id = p_actor_id
    ORDER BY d.created_at DESC, d.id DESC;
$$;

COMMIT;
