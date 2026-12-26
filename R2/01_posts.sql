-- OldVK: R2 — публикации (FR-10 — FR-12).
-- Запускать на существующей базе R1 после создания auth.users.
-- Повторный запуск не удаляет и не изменяет существующие строки.

BEGIN;

CREATE SCHEMA IF NOT EXISTS content;

CREATE TABLE IF NOT EXISTS content.posts (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    author_id BIGINT NOT NULL,
    body TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_posts PRIMARY KEY (id),

    -- Автор публикации — существующий пользователь R1.
    -- Удаление автора при наличии публикаций запрещено.
    CONSTRAINT fk_posts_author FOREIGN KEY (author_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    -- Запрещены пустые строки и текст только из пробельных символов.
    CONSTRAINT ck_posts_body_not_blank CHECK (body ~ '[^[:space:]]'),

    -- Изменение не может предшествовать созданию записи.
    CONSTRAINT ck_posts_updated_at CHECK (updated_at >= created_at)
);

-- Стена автора: новые публикации сверху; id разрешает совпадения времени.
-- Тот же индекс подходит для выборки публикаций авторов ленты.
CREATE INDEX IF NOT EXISTS ix_posts_author_created_at
    ON content.posts (author_id, created_at DESC, id DESC);

COMMIT;
