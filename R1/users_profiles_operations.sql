-- FR-01, FR-02. Регистрация пользователя и создание профиля.
CREATE OR REPLACE FUNCTION auth.register_user(
    p_email TEXT,
    p_password_hash TEXT,
    p_first_name TEXT,
    p_last_name TEXT,
    p_birth_date DATE DEFAULT NULL,
    p_city TEXT DEFAULT NULL,
    p_about TEXT DEFAULT NULL
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_user_id BIGINT;
BEGIN
    -- Создание учетной записи
    INSERT INTO auth.users (
        email,
        password_hash
    )
    VALUES (
        LOWER(TRIM(p_email)),
        p_password_hash
    )
    RETURNING id INTO v_user_id;

    -- Создание связанного профиля
    INSERT INTO social.profiles (
        user_id,
        first_name,
        last_name,
        birth_date,
        city,
        about
    )
    VALUES (
        v_user_id,
        p_first_name,
        p_last_name,
        p_birth_date,
        p_city,
        p_about
    );

    -- Возвращаем ID зарегистрированного пользователя
    RETURN v_user_id;
END;
$$;

-- FR-05. Просмотр публичной информации профиля.
CREATE OR REPLACE VIEW social.public_profiles AS
SELECT
    user_id,
    first_name,
    last_name,
    birth_date,
    city,
    about,
    updated_at
FROM social.profiles;

-- FR-03. Редактирование личного профиля.
CREATE OR REPLACE FUNCTION social.update_profile(
    p_actor_id BIGINT,
    p_profile_user_id BIGINT,
    p_first_name TEXT,
    p_last_name TEXT,
    p_birth_date DATE,
    p_city TEXT,
    p_about TEXT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
BEGIN
    -- Проверка соответствия действующего пользователя
    -- владельцу редактируемого профиля
    IF p_actor_id IS NULL
       OR p_actor_id IS DISTINCT FROM p_profile_user_id THEN
        RAISE EXCEPTION
            'Нельзя редактировать чужой профиль'
            USING ERRCODE = '42501';
    END IF;

    -- Обновление личной информации
    UPDATE social.profiles
    SET
        first_name = p_first_name,
        last_name = p_last_name,
        birth_date = p_birth_date,
        city = p_city,
        about = p_about,
        updated_at = CURRENT_TIMESTAMP
    WHERE user_id = p_profile_user_id;

    -- Проверка существования профиля
    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Профиль пользователя не найден'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN p_profile_user_id;
END;
$$;