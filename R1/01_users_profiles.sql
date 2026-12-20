-- OldVK: R1 — пользователи и профили.
-- Требования: FR-01, FR-02, FR-03, FR-05.
-- Запускать первым в новой учебной БД PostgreSQL.
-- Скрипт создаёт только начальную структуру, без демонстрационных данных.

BEGIN;

-- Разделение данных по функциональным областям.
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS social;

-- Учётная запись пользователя.
CREATE TABLE IF NOT EXISTS auth.users (
    id BIGINT GENERATED ALWAYS AS IDENTITY,
    email VARCHAR(255) NOT NULL,
    password_hash TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT pk_users PRIMARY KEY (id),
    CONSTRAINT uq_users_email UNIQUE (email),

    -- В рамках продукта email хранится в нижнем регистре без пробелов.
    CONSTRAINT ck_users_email_normalized CHECK (
        email <> ''
        AND email = LOWER(email)
        AND email !~ '[[:space:]]'
    ),

    -- Проверка непустого значения не подтверждает, что это корректный хеш.
    CONSTRAINT ck_users_password_hash_not_blank CHECK (
        password_hash ~ '[^[:space:]]'
    )
);

-- Личный профиль пользователя.
CREATE TABLE IF NOT EXISTS social.profiles (
    user_id BIGINT,
    first_name VARCHAR(100) NOT NULL,
    last_name VARCHAR(100) NOT NULL,
    birth_date DATE,
    city VARCHAR(100),
    about TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    -- Общий идентификатор для пользователя и его профиля.
    CONSTRAINT pk_profiles PRIMARY KEY (user_id),
    CONSTRAINT fk_profiles_user FOREIGN KEY (user_id)
        REFERENCES auth.users (id)
        ON DELETE RESTRICT,

    CONSTRAINT ck_profiles_first_name_not_blank CHECK (
        first_name ~ '[^[:space:]]'
    ),
    CONSTRAINT ck_profiles_last_name_not_blank CHECK (
        last_name ~ '[^[:space:]]'
    )
);

COMMIT;
