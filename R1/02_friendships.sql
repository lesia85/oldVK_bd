-- oldvk R1 - заявки в друзья и дружеские связи (FR-06 - FR-09)
-- запускать после 01_users_profiles.sql, повторный запуск ничего не ломает

BEGIN;

-- заявки в друзья
CREATE TABLE IF NOT EXISTS social.friend_requests (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    sender_id BIGINT NOT NULL,
    receiver_id BIGINT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'pending',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    responded_at TIMESTAMPTZ,

    CONSTRAINT pk_friend_requests PRIMARY KEY (id),
    CONSTRAINT fk_friend_requests_sender FOREIGN KEY (sender_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_friend_requests_receiver FOREIGN KEY (receiver_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    -- R1-BR-03, заявку самому себе отправить нельзя
    CONSTRAINT ck_friend_requests_not_self CHECK (sender_id <> receiver_id),

    -- R1-BR-05, статус берется только из фиксированного списка
    CONSTRAINT ck_friend_requests_status CHECK (
        status IN ('pending', 'accepted', 'rejected', 'cancelled')
    ),

    -- у ожидающей заявки еще нет времени ответа, у остальных оно обязательно
    -- и не может быть раньше создания заявки
    CONSTRAINT ck_friend_requests_responded_at CHECK (
        (status = 'pending' AND responded_at IS NULL)
        OR (status <> 'pending' AND responded_at IS NOT NULL
            AND responded_at >= created_at)
    )
);

-- R1-BR-04, для пары пользователей допускается только одна ожидающая заявка.
-- LEAST и GREATEST приводят пару к одному виду (меньший id, больший id),
-- поэтому заявки A->B и B->A попадают в один ключ, встречная заявка тоже запрещается. 
-- условие WHERE учитывает только ожидающие заявки, так что после отказа можно отправить новую заявку
CREATE UNIQUE INDEX IF NOT EXISTS uq_friend_requests_active_pair
    ON social.friend_requests (
        LEAST(sender_id, receiver_id),
        GREATEST(sender_id, receiver_id)
    )
    WHERE status = 'pending';

-- быстрый вывод входящих и исходящих заявок, новые сверху
CREATE INDEX IF NOT EXISTS ix_friend_requests_receiver_status
    ON social.friend_requests (receiver_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_friend_requests_sender_status
    ON social.friend_requests (sender_id, status, created_at DESC);

-- дружеские связи
CREATE TABLE IF NOT EXISTS social.friendships (
    user_low_id BIGINT NOT NULL,
    user_high_id BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    -- одна строка на пару, составной ключ не дает записать дубль
    CONSTRAINT pk_friendships PRIMARY KEY (user_low_id, user_high_id),
    CONSTRAINT fk_friendships_user_low FOREIGN KEY (user_low_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,
    CONSTRAINT fk_friendships_user_high FOREIGN KEY (user_high_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    -- R1-BR-07, меньший id всегда слева. так пара (2, 1) не может появиться
    -- рядом с (1, 2), а дружба с самим собой (1, 1) не проходит проверку
    CONSTRAINT ck_friendships_canonical_pair CHECK (user_low_id < user_high_id)
);

-- первичный ключ ищет друзей по user_low_id, этот индекс нужен
-- для пользователя, который в паре стоит справа
CREATE INDEX IF NOT EXISTS ix_friendships_user_high_id
    ON social.friendships (user_high_id, user_low_id);

COMMIT;
