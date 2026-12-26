-- OldVK: R3 — проверка конкурентного создания личного диалога.
-- R3-BR-02 и R3-BR-08. Выполнять по блокам, НЕ весь файл сразу.
-- Использовать отдельную тестовую копию базы, где еще нет этих пользователей.
-- После проверки тестовые записи останутся в этой копии.
-- При повторной проверке использовать новую копию или новые тестовые email.

-- Шаг 1. В любой вкладке: создать двух тестовых пользователей.
SELECT auth.register_user('r3.concurrent.a@example.invalid',
                          'test_hash_a', 'Иван', 'Конкурентный');
SELECT auth.register_user('r3.concurrent.b@example.invalid',
                          'test_hash_b', 'Анна', 'Конкурентная');

-- Шаг 2. Вкладка A: начать транзакцию, создать диалог, НЕ фиксировать.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT messaging.get_or_create_dialog(
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.a@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.b@example.invalid')
) AS dialog_id_a;

-- Шаг 3. Вкладка B (другое соединение с той же БД):
-- Выполнить BEGIN и SELECT отдельно. SELECT должен ожидать транзакцию A.
BEGIN ISOLATION LEVEL READ COMMITTED;
SELECT messaging.get_or_create_dialog(
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.b@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.a@example.invalid')
) AS dialog_id_b;

-- Шаг 4. Вернуться во вкладку A и выполнить:
COMMIT;

-- Шаг 5. Вкладка B: SELECT должен завершиться с тем же ID, что и A.
-- Сравнить фактические ID; затем выполнить во вкладке B:
COMMIT;

-- Шаг 6. В любой вкладке: должна остаться одна строка для пары.
SELECT COUNT(*) AS dialogs_count, MIN(d.id) AS dialog_id
FROM messaging.dialogs AS d
WHERE d.user_low_id = LEAST(
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.a@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.b@example.invalid')
)
AND d.user_high_id = GREATEST(
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.a@example.invalid'),
    (SELECT id FROM auth.users WHERE email = 'r3.concurrent.b@example.invalid')
);

-- Ожидается dialogs_count = 1 и возврат одинакового ID в обеих вкладках.
-- Фактический результат записать после запуска, а не заранее.
