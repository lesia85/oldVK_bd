-- oldvk R3 - сообщения личных диалогов (FR-17, FR-19)
-- запускать на базе R2 после R3/01_dialogs.sql, повторный запуск ничего не ломает

BEGIN;

CREATE SCHEMA IF NOT EXISTS messaging;

-- сообщения личных диалогов
CREATE TABLE IF NOT EXISTS messaging.messages (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    dialog_id BIGINT NOT NULL,
    sender_id BIGINT NOT NULL,
    body TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    read_at TIMESTAMPTZ,

    CONSTRAINT pk_messages PRIMARY KEY (id),

    -- сообщение относится к существующему диалогу
    -- удаление диалогов в R3 не предусмотрено, поэтому история переписки защищена от удаления
    CONSTRAINT fk_messages_dialog FOREIGN KEY (dialog_id)
        REFERENCES messaging.dialogs (id)
        ON DELETE RESTRICT,

    -- отправитель - существующий пользователь
    -- удаление пользователя, у которого есть сообщения, запрещено
    CONSTRAINT fk_messages_sender FOREIGN KEY (sender_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    -- R3-BR-04, пустой текст и текст из одних пробельных символов не допускаются
    CONSTRAINT ck_messages_body_not_blank CHECK (body ~ '[^[:space:]]'),

    -- пустой read_at означает непрочитанное сообщение
    -- время прочтения не может быть раньше времени отправки
    CONSTRAINT ck_messages_read_at CHECK (read_at IS NULL OR read_at >= created_at)
);

-- R3-BR-03, отправитель должен быть участником диалога
-- проверка идет прямо по messaging.dialogs, поэтому скрипт работает и до dialogs_operations.sql
CREATE OR REPLACE FUNCTION messaging.check_message_sender_member()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_low BIGINT;
    v_high BIGINT;
BEGIN
    SELECT d.user_low_id, d.user_high_id
    INTO v_low, v_high
    FROM messaging.dialogs AS d
    WHERE d.id = NEW.dialog_id;

    -- диалога нет, дальше внешний ключ fk_messages_dialog вернет ошибку 23503
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    IF NEW.sender_id IS DISTINCT FROM v_low
       AND NEW.sender_id IS DISTINCT FROM v_high THEN
        -- несуществующего отправителя отклонит внешний ключ fk_messages_sender с ошибкой 23503
        IF NEW.sender_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1 FROM auth.users AS u WHERE u.id = NEW.sender_id
           ) THEN
            RETURN NEW;
        END IF;

        RAISE EXCEPTION 'Отправитель не является участником диалога'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$$;

-- триггер срабатывает при вставке и при смене диалога или отправителя
-- отметка прочтения меняет только read_at и эту проверку не запускает
DROP TRIGGER IF EXISTS trg_messages_sender_member ON messaging.messages;
CREATE TRIGGER trg_messages_sender_member
    BEFORE INSERT OR UPDATE OF dialog_id, sender_id ON messaging.messages
    FOR EACH ROW
    EXECUTE FUNCTION messaging.check_message_sender_member();

-- история диалога выводится от старых сообщений к новым
-- id задает порядок, если время отправки у нескольких сообщений совпало
CREATE INDEX IF NOT EXISTS ix_messages_dialog_created_at
    ON messaging.messages (dialog_id, created_at ASC, id ASC);

-- непрочитанные сообщения диалога для отметки прочтения и подсчета (FR-20, FR-21)
-- в индекс попадают только строки с пустым read_at
CREATE INDEX IF NOT EXISTS ix_messages_dialog_unread
    ON messaging.messages (dialog_id, sender_id)
    WHERE read_at IS NULL;

COMMIT;
