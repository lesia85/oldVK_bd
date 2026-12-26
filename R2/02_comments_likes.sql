-- oldvk R2 - комментарии и лайки публикаций (FR-13, FR-14)
-- запускать на базе R1 после R2/01_posts.sql, повторный запуск ничего не ломает

BEGIN;

CREATE SCHEMA IF NOT EXISTS content;

-- комментарии к публикациям
CREATE TABLE IF NOT EXISTS content.comments (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    post_id BIGINT NOT NULL,
    author_id BIGINT NOT NULL,
    body TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_comments PRIMARY KEY (id),

    -- R2-BR-04, комментарий относится к существующей публикации
    -- R2-BR-06, при удалении публикации ее комментарии удаляются вместе с ней
    CONSTRAINT fk_comments_post FOREIGN KEY (post_id)
        REFERENCES content.posts (id)
        ON DELETE CASCADE,

    -- R2-BR-01, автор комментария - существующий пользователь
    -- удаление пользователя, у которого есть комментарии, запрещено
    CONSTRAINT fk_comments_author FOREIGN KEY (author_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    -- R2-BR-02, пустой текст и текст из одних пробельных символов не допускаются
    CONSTRAINT ck_comments_body_not_blank CHECK (body ~ '[^[:space:]]')
);

-- комментарии одной публикации выводятся от старых к новым
-- id задает порядок, если время создания у нескольких комментариев совпало
CREATE INDEX IF NOT EXISTS ix_comments_post_created_at
    ON content.comments (post_id, created_at ASC, id ASC);

-- лайки публикаций
CREATE TABLE IF NOT EXISTS content.post_likes (
    post_id BIGINT NOT NULL,
    user_id BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    -- R2-BR-05, один пользователь ставит публикации не больше одного лайка
    -- этот же ключ ищет все лайки одной публикации, отдельный индекс по post_id не нужен
    CONSTRAINT pk_post_likes PRIMARY KEY (post_id, user_id),

    -- R2-BR-06, при удалении публикации ее лайки удаляются вместе с ней
    CONSTRAINT fk_post_likes_post FOREIGN KEY (post_id)
        REFERENCES content.posts (id)
        ON DELETE CASCADE,

    -- лайк ставит существующий пользователь
    -- удаление пользователя, у которого есть лайки, запрещено
    CONSTRAINT fk_post_likes_user FOREIGN KEY (user_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT
);

COMMIT;
