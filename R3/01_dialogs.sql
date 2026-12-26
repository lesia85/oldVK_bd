-- OldVK: R3 — личные диалоги (FR-16, FR-18).
-- Выполнять на существующей базе R2; требуется auth.users из R1.
-- Миграция добавляет новые объекты, не изменяя данные R1 и R2.

BEGIN;

CREATE SCHEMA IF NOT EXISTS messaging;

CREATE TABLE IF NOT EXISTS messaging.dialogs (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    user_low_id BIGINT NOT NULL,
    user_high_id BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_dialogs PRIMARY KEY (id),

    -- Оба участника должны существовать.
    CONSTRAINT fk_dialogs_user_low FOREIGN KEY (user_low_id)
        REFERENCES auth.users (id) ON DELETE RESTRICT,
    CONSTRAINT fk_dialogs_user_high FOREIGN KEY (user_high_id)
        REFERENCES auth.users (id) ON DELETE RESTRICT,

    -- Два различных пользователя; меньший идентификатор всегда слева.
    CONSTRAINT ck_dialogs_canonical_pair CHECK (user_low_id < user_high_id),

    -- Для одной неупорядоченной пары разрешен только один диалог.
    CONSTRAINT uq_dialogs_pair UNIQUE (user_low_id, user_high_id)
);

-- Индекс UNIQUE уже поддерживает поиск по user_low_id.
-- Дополнительный индекс нужен для поиска диалогов пользователя справа.
CREATE INDEX IF NOT EXISTS ix_dialogs_user_high_id
    ON messaging.dialogs (user_high_id, user_low_id);

COMMIT;
