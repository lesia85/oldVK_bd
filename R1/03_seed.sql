-- OldVK: R1 — демонстрационные данные.
-- Повторный запуск не создаёт дубликатов.

BEGIN;

SELECT auth.register_user(
    v.email, v.password_hash, v.first_name, v.last_name,
    v.birth_date, v.city, v.about
)
FROM (VALUES
    ('ivan.petrov@oldvk.test',    'demo_hash_01', 'Иван',    'Петров',   DATE '2001-04-12', 'Пермь',        'Увлекаюсь базами данных.'),
    ('anna.smirnova@oldvk.test',  'demo_hash_02', 'Анна',    'Смирнова', DATE '2002-09-25', 'Пермь',        'Люблю настольные игры.'),
    ('dmitry.sokolov@oldvk.test', 'demo_hash_03', 'Дмитрий', 'Соколов',  DATE '2000-11-03', 'Екатеринбург', 'Фотография и походы.'),
    ('elena.kozlova@oldvk.test',  'demo_hash_04', 'Елена',   'Козлова',  DATE '2001-07-19', 'Москва',       'Читаю фантастику.'),
    ('ivan.sokolov@oldvk.test',   'demo_hash_05', 'Иван',    'Соколов',  DATE '2003-01-15', 'Пермь',        NULL),
    ('maria.petrova@oldvk.test',  'demo_hash_06', 'Мария',   'Петрова',  NULL,              'Екатеринбург', NULL),
    ('alex.volkov@oldvk.test',    'demo_hash_07', 'Алексей', 'Волков',   NULL,              NULL,           NULL)
) AS v(email, password_hash, first_name, last_name, birth_date, city, about)
WHERE NOT EXISTS (
    SELECT 1 FROM auth.users u WHERE u.email = v.email
);

COMMIT;

-- Ожидается 7 строк.
SELECT u.id, u.email, p.first_name, p.last_name, p.city
FROM auth.users u
JOIN social.profiles p ON p.user_id = u.id
WHERE u.email LIKE '%@oldvk.test'
ORDER BY u.id;