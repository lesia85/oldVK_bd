-- OldVK: R1 - проверки пользователей и профилей.
-- Ответственная: Морозова Анастасия, РИС-25-4.
-- Идентификаторы UP-01 - UP-19 соответствуют протоколу
-- users_profiles_test_protocol.md.
--
-- Порядок воспроизведения:
-- 1. Создать отдельную чистую учебную БД PostgreSQL.
-- 2. Выполнить 01_users_profiles.sql и users_profiles_operations.sql.
-- 3. Открыть Query Tool этой БД в pgAdmin с Auto-commit.
-- 4. Выполнять блоки ниже последовательно, выделяя каждый запрос отдельно.
--    Запросы с ожидаемыми ошибками должны завершаться ошибкой.
--    Не запускать весь файл целиком: ожидаемые ошибки могут остановить выполнение.
-- 5. UP-10 и UP-19 выполнять по специальным инструкциям внутри этих блоков.
--
-- Не запускать сценарий повторно в той же БД без отдельной подготовки:
-- тесты создают две вымышленные учётные записи, а UP-02 и UP-08
-- требуют отсутствия соответствующих email до регистрации.
-- Для повторного запуска лучше использовать новую тестовую БД.
-- В текущей учебной БД, где тесты уже выполнены вручную,
-- этот файл служит воспроизводимым описанием проверок.
-- Указанные значения password_hash - тестовые заглушки, не настоящие пароли.
-- ID пользователей в запросах определяются по уникальному email.



-- UP-01. Проверка создания двух основных таблиц

-- Ожидается: auth.users и social.profiles.
-- Представление social.public_profiles исключается из результата.

SELECT
    table_schema,
    table_name
FROM information_schema.tables
WHERE table_type = 'BASE TABLE'
  AND (
      (table_schema = 'auth' AND table_name = 'users')
      OR
      (table_schema = 'social' AND table_name = 'profiles')
  )
ORDER BY table_schema, table_name;



-- UP-11. Проверка атрибутов, типов данных и допустимости NULL

-- Ожидается: 11 атрибутов, согласно словарю данных.

SELECT
    table_schema,
    table_name,
    column_name,
    data_type,
    character_maximum_length,
    is_nullable
FROM information_schema.columns
WHERE (table_schema = 'auth' AND table_name = 'users')
   OR (table_schema = 'social' AND table_name = 'profiles')
ORDER BY table_schema, table_name, ordinal_position;



-- UP-12. Проверка наличия PK, FK, UNIQUE и CHECK

-- Ожидается: 8 именованных ограничений.

SELECT
    n.nspname AS schema_name,
    t.relname AS table_name,
    c.conname AS constraint_name,
    pg_get_constraintdef(c.oid) AS constraint_definition
FROM pg_constraint c
JOIN pg_class t
    ON c.conrelid = t.oid
JOIN pg_namespace n
    ON t.relnamespace = n.oid
WHERE (
    (n.nspname = 'auth' AND t.relname = 'users')
    OR
    (n.nspname = 'social' AND t.relname = 'profiles')
)
AND c.contype IN ('p', 'f', 'u', 'c')
ORDER BY schema_name, table_name, constraint_name;



-- UP-02. Регистрация, нормализация email и создание профиля

-- Предусловие: пользователи с тестовыми email ещё не созданы.
-- Ожидается: fixtures_count = 0.
-- Если получено другое значение, не продолжать: использовать новую БД.

SELECT COUNT(*) AS fixtures_count
FROM auth.users
WHERE email IN (
    'test@example.invalid',
    'viewer@example.invalid',
    'rollback_test@example.invalid',
    'invalid@example.invalid',
    'empty_hash@example.invalid'
);

-- Ожидается: возвращается сгенерированный идентификатор пользователя.

SELECT auth.register_user(
    '  TEST@example.invalid  ',
    'demo_hash_for_testing_only',
    'Иван',
    'Иванов',
    '2000-05-15',
    'Москва',
    'Тестовый пользователь'
) AS user_id;

-- Ожидается: одна связанная строка с нормализованным email.

SELECT
    u.id,
    u.email,
    p.first_name,
    p.last_name,
    p.birth_date,
    p.city,
    p.about
FROM auth.users u
JOIN social.profiles p
    ON u.id = p.user_id
WHERE u.email = 'test@example.invalid';



-- UP-03. Уникальность email

-- Ожидаемая ошибка: 23505, uq_users_email.

SELECT auth.register_user(
    'TEST@example.invalid',
    'another_demo_hash',
    'Петр',
    'Петров'
);

-- После ошибки выполнить отдельно. Ожидается users_count = 1.

SELECT COUNT(*) AS users_count
FROM auth.users
WHERE email = 'test@example.invalid';



-- UP-07 и UP-09. Проверка пустого имени и атомарности регистрации

-- Ожидаемая ошибка: 23514, ck_profiles_first_name_not_blank.
-- Ошибка происходит при создании профиля после вставки учётной записи.

SELECT auth.register_user(
    'rollback_test@example.invalid',
    'demo_hash_for_testing_only',
    '',
    'Сидоров'
);

-- После ошибки выполнить отдельно.
-- Ожидается: учётная запись не сохранена, users_count = 0.

SELECT COUNT(*) AS users_count
FROM auth.users
WHERE email = 'rollback_test@example.invalid';



-- UP-13. Просмотр публичной информации профиля

-- Ожидается: одна строка профиля без email и password_hash.
-- Поиск ID по email здесь используется только в доверенном тестовом контексте.

SELECT *
FROM social.public_profiles
WHERE user_id = (
    SELECT id
    FROM auth.users
    WHERE email = 'test@example.invalid'
);



-- UP-14. Редактирование своего профиля

-- Ожидается: возвращается идентификатор изменённого профиля.

SELECT social.update_profile(
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    'Иван',
    'Иванов',
    '2000-05-15',
    'Санкт-Петербург',
    'Обновленный тестовый профиль'
) AS updated_user_id;

-- Ожидается: новые город и описание, updated_at обновлён.

SELECT *
FROM social.public_profiles
WHERE user_id = (
    SELECT id
    FROM auth.users
    WHERE email = 'test@example.invalid'
);



-- UP-08. Регистрация без необязательных полей

-- Ожидается: создаётся второй пользователь и профиль.

SELECT auth.register_user(
    'viewer@example.invalid',
    'demo_hash_for_testing_only',
    'Анна',
    'Смирнова'
) AS second_user_id;

-- Ожидается: birth_date, city и about равны NULL.

SELECT user_id, first_name, last_name, birth_date, city, about
FROM social.profiles
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'viewer@example.invalid'
);



-- UP-15. Запрет редактирования чужого профиля

-- Ожидаемая ошибка: 42501, несовпадение ID в доверенном контексте.
-- Проверяется бизнес-правило функции, а не полноценная аутентификация.

SELECT social.update_profile(
    (SELECT id FROM auth.users WHERE email = 'viewer@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    'Другое имя',
    'Иванов',
    '2000-05-15',
    'Казань',
    'Чужое изменение профиля'
);

-- Ожидается: исходные данные профиля и updated_at не изменились.

SELECT *
FROM social.public_profiles
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'test@example.invalid'
);



-- UP-06. Невозможность создания второго профиля (PRIMARY KEY)

-- Ожидаемая ошибка: 23505, pk_profiles.

INSERT INTO social.profiles (
    user_id,
    first_name,
    last_name
)
VALUES (
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    'Второй',
    'Профиль'
);



-- UP-05. Ссылочная целостность (FOREIGN KEY)

-- Предусловие: пользователя с ID -1 нет в чистой тестовой БД.
-- Ожидаемая ошибка: 23503, fk_profiles_user.

INSERT INTO social.profiles (
    user_id,
    first_name,
    last_name
)
VALUES (
    -1,
    'Несуществующий',
    'Пользователь'
);

-- Ожидается: два корректных профиля.
-- У второго тестового пользователя необязательные поля NULL.

SELECT
    user_id,
    first_name,
    last_name,
    birth_date,
    city,
    about
FROM social.profiles
ORDER BY user_id;



-- UP-04. Нормализация email на уровне таблицы (CHECK)

-- Ожидаемая ошибка: 23514, ck_users_email_normalized.

INSERT INTO auth.users (email, password_hash)
VALUES ('INVALID@example.invalid', 'demo_hash');



-- UP-16. Проверка непустого password_hash (CHECK)

-- Ожидаемая ошибка: 23514, ck_users_password_hash_not_blank.

INSERT INTO auth.users (email, password_hash)
VALUES ('empty_hash@example.invalid', '');



-- UP-17. Проверка фамилии из пробельных символов (CHECK)

-- Ожидаемая ошибка: 23514, ck_profiles_last_name_not_blank.

UPDATE social.profiles
SET last_name = '   '
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'test@example.invalid'
);



-- UP-18. Проверка обязательного имени (NOT NULL)

-- Ожидаемая ошибка: 23502.

UPDATE social.profiles
SET first_name = NULL
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'test@example.invalid'
);



-- UP-10. Повторный запуск начального DDL и сохранность данных

-- ВАЖНО: все действия этой проверки выполнить в одном Query Tool.
-- Для надёжности скопировать в одну вкладку:
--   1) команды создания снимков ниже;
--   2) полный актуальный код 01_users_profiles.sql с BEGIN и COMMIT;
--   3) запрос сравнения, приведённый после комментария.
-- Затем выделить весь собранный блок и запустить одним F5.
-- DDL не дублируется в этом файле, чтобы проверялся оригинальный скрипт.
-- Удаляются только временные таблицы текущей SQL-сессии.

DROP TABLE IF EXISTS pg_temp.users_before;
DROP TABLE IF EXISTS pg_temp.profiles_before;

CREATE TEMP TABLE users_before AS
SELECT * FROM auth.users;

CREATE TEMP TABLE profiles_before AS
SELECT * FROM social.profiles;

-- ЗДЕСЬ при воспроизведении UP-10 выполнить 01_users_profiles.sql целиком.
-- Ожидается: существующие объекты пропущены, транзакция завершена COMMIT.

-- Сравнение числа и содержимого всех строк в обоих направлениях.
-- Ожидается: для каждой таблицы count_before = count_after = 2,
-- data_unchanged = TRUE.

SELECT
    'auth.users' AS table_name,
    (SELECT COUNT(*) FROM users_before) AS count_before,
    (SELECT COUNT(*) FROM auth.users) AS count_after,
    NOT EXISTS (
        (SELECT * FROM users_before
         EXCEPT ALL
         SELECT * FROM auth.users)
        UNION ALL
        (SELECT * FROM auth.users
         EXCEPT ALL
         SELECT * FROM users_before)
    ) AS data_unchanged

UNION ALL

SELECT
    'social.profiles',
    (SELECT COUNT(*) FROM profiles_before),
    (SELECT COUNT(*) FROM social.profiles),
    NOT EXISTS (
        (SELECT * FROM profiles_before
         EXCEPT ALL
         SELECT * FROM social.profiles)
        UNION ALL
        (SELECT * FROM social.profiles
         EXCEPT ALL
         SELECT * FROM profiles_before)
    );



-- UP-19. Явный откат транзакции (ROLLBACK)

-- Выполнить BEGIN, UPDATE через функцию и SELECT вместе.
-- Ожидается: временные город и описание видны внутри транзакции.
-- Не закрывать вкладку Query Tool и не выполнять COMMIT.

BEGIN;

SELECT social.update_profile(
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'test@example.invalid'),
    'Иван',
    'Иванов',
    '2000-05-15',
    'Временный город',
    'Временное описание'
);

SELECT
    user_id,
    city,
    about,
    updated_at
FROM social.public_profiles
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'test@example.invalid'
);

-- Выполнить отдельно в той же вкладке.

ROLLBACK;

-- Ожидается: город Санкт-Петербург, обновлённое тестовое
-- описание и прежнее значение updated_at восстановились.

SELECT
    user_id,
    city,
    about,
    updated_at
FROM social.public_profiles
WHERE user_id = (
    SELECT id FROM auth.users WHERE email = 'test@example.invalid'
);

-- Конец проверок блока пользователей и профилей.
-- Фактические результаты ручных запусков зафиксированы в протоколе.
