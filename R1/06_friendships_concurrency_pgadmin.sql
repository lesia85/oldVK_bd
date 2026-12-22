-- oldvk R1 - сценарий демонстрации конкурентного доступа в pgAdmin (2 сессии)
-- файл не запускать целиком - открывать две вкладки Query Tool (сессия 1 и сессия 2)
-- и выполнять нужные блоки по очереди, выделяя блок мышью и нажимая F5

-- ============================================================================
-- шаг 0, подготовка тестовых пользователей и одной ожидающей заявки (сессия 1)
-- ============================================================================
-- создаются два отдельных пользователя conc.a и conc.b, чтобы не трогать seed,
-- и одна активная заявка от conc.a к conc.b для первого сценария
DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
BEGIN
    SELECT id INTO v_a FROM auth.users WHERE email = 'conc.a@oldvk.local';
    IF v_a IS NULL THEN
        v_a := auth.register_user(
            'conc.a@oldvk.local', 'demo_hash_a', 'Антон', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    SELECT id INTO v_b FROM auth.users WHERE email = 'conc.b@oldvk.local';
    IF v_b IS NULL THEN
        v_b := auth.register_user(
            'conc.b@oldvk.local', 'demo_hash_b', 'Борис', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    DELETE FROM social.friendships
    WHERE user_low_id = LEAST(v_a, v_b) AND user_high_id = GREATEST(v_a, v_b);

    DELETE FROM social.friend_requests
    WHERE LEAST(sender_id, receiver_id) = LEAST(v_a, v_b)
      AND GREATEST(sender_id, receiver_id) = GREATEST(v_a, v_b);

    PERFORM * FROM social.send_friend_request(v_a, v_b);
END;
$$;

-- просмотр подготовленных id пользователей и id ожидающей заявки
SELECT
    fr.id AS request_id,
    fr.sender_id,
    fr.receiver_id,
    fr.status
FROM social.friend_requests AS fr
JOIN auth.users AS ua ON ua.id = fr.sender_id
JOIN auth.users AS ub ON ub.id = fr.receiver_id
WHERE ua.email = 'conc.a@oldvk.local'
  AND ub.email = 'conc.b@oldvk.local'
ORDER BY fr.id DESC;


-- ============================================================================
-- сценарий 1 - одновременное принятие одной заявки (R1-BR-05, R1-BR-08, FOR UPDATE)
-- ============================================================================

-- шаг 1.1 (сессия 1) - начать транзакцию и принять заявку, но пока не делать COMMIT;
-- внутри respond_friend_request выполняется SELECT ... FOR UPDATE, строка заявки блокируется
BEGIN;
SELECT *
FROM social.respond_friend_request(
    (
        SELECT fr.id
        FROM social.friend_requests AS fr
        JOIN auth.users AS ua ON ua.id = fr.sender_id
        JOIN auth.users AS ub ON ub.id = fr.receiver_id
        WHERE ua.email = 'conc.a@oldvk.local'
          AND ub.email = 'conc.b@oldvk.local'
          AND fr.status = 'pending'
        ORDER BY fr.id DESC
        LIMIT 1
    ),
    (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local'),
    TRUE
);

-- шаг 1.2 (сессия 2) - пока сессия 1 не сделала COMMIT, запустить тот же запрос;
-- сессия 2 остановится в ожидании блокировки FOR UPDATE на строке заявки
BEGIN;
SELECT *
FROM social.respond_friend_request(
    (
        SELECT fr.id
        FROM social.friend_requests AS fr
        JOIN auth.users AS ua ON ua.id = fr.sender_id
        JOIN auth.users AS ub ON ub.id = fr.receiver_id
        WHERE ua.email = 'conc.a@oldvk.local'
          AND ub.email = 'conc.b@oldvk.local'
          AND fr.status = 'pending'
        ORDER BY fr.id DESC
        LIMIT 1
    ),
    (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local'),
    TRUE
);

-- шаг 1.3 (сессия 1) - зафиксировать транзакцию;
-- сразу после этого сессия 2 разблокируется и получит ошибку
-- "Заявка уже обработана и не ожидает ответа" (код 22023)
COMMIT;

-- шаг 1.4 (сессия 2) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 1.5 (любая сессия) - проверить, что заявка принята один раз и дружба одна
SELECT
    f.user_low_id,
    f.user_high_id,
    f.created_at
FROM social.friendships AS f
WHERE f.user_low_id = LEAST(
          (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
          (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
      )
  AND f.user_high_id = GREATEST(
          (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
          (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
      );


-- ============================================================================
-- сценарий 2 - одновременные встречные заявки A->B и B->A (R1-BR-04)
-- ============================================================================

-- шаг 2.0 (сессия 1) - удалить дружбу из сценария 1, чтобы пара могла снова слать заявки
SELECT social.remove_friend(
    (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
    (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
);

-- шаг 2.1 (сессия 1) - начать транзакцию и отправить заявку A->B без COMMIT;
-- индекс uq_friend_requests_active_pair удерживает блокировку на канонической паре
BEGIN;
SELECT *
FROM social.send_friend_request(
    (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
    (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
);

-- шаг 2.2 (сессия 2) - пока сессия 1 не сделала COMMIT, отправить встречную заявку B->A;
-- проверка EXISTS не видит незафиксированную строку сессии 1,
-- поэтому сессия 2 доходит до INSERT и ждет на уникальном индексе uq_friend_requests_active_pair
BEGIN;
SELECT *
FROM social.send_friend_request(
    (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local'),
    (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local')
);

-- шаг 2.3 (сессия 1) - зафиксировать транзакцию;
-- сразу после этого сессия 2 разблокируется и получит ошибку unique_violation (код 23505)
COMMIT;

-- шаг 2.4 (сессия 2) - закрыть транзакцию после ошибки
ROLLBACK;

-- шаг 2.5 (любая сессия) - проверить, что активная заявка для пары ровно одна
SELECT
    fr.id,
    fr.sender_id,
    fr.receiver_id,
    fr.status
FROM social.friend_requests AS fr
WHERE LEAST(fr.sender_id, fr.receiver_id) = LEAST(
          (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
          (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
      )
  AND GREATEST(fr.sender_id, fr.receiver_id) = GREATEST(
          (SELECT id FROM auth.users WHERE email = 'conc.a@oldvk.local'),
          (SELECT id FROM auth.users WHERE email = 'conc.b@oldvk.local')
      )
  AND fr.status = 'pending';


-- ============================================================================
-- очистка тестовых данных после демонстрации (сессия 1)
-- ============================================================================
-- удаление идет от зависимых таблиц к родительской auth.users из-за ON DELETE RESTRICT
BEGIN;

DELETE FROM social.friendships
WHERE user_low_id IN (SELECT id FROM auth.users WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local'))
   OR user_high_id IN (SELECT id FROM auth.users WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local'));

DELETE FROM social.friend_requests
WHERE sender_id IN (SELECT id FROM auth.users WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local'))
   OR receiver_id IN (SELECT id FROM auth.users WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local'));

DELETE FROM social.profiles
WHERE user_id IN (SELECT id FROM auth.users WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local'));

DELETE FROM auth.users
WHERE email IN ('conc.a@oldvk.local', 'conc.b@oldvk.local');

COMMIT;
