-- oldvk R2 - сценарий демонстрации конкурентного доступа к комментариям и лайкам в pgAdmin (2 вкладки)
-- файл не запускать целиком - открыть две вкладки Query Tool (вкладка A и вкладка B)
-- и выполнять нужные блоки по очереди, выделяя блок мышью и нажимая F5
-- запускать после R2/posts_operations.sql, R2/02_comments_likes.sql и R2/comments_likes_operations.sql

-- шаг 0, подготовка тестовых пользователей и публикаций (вкладка A)
-- создаются два отдельных пользователя conc.likes.a и conc.likes.b, чтобы не трогать seed
-- conc.likes.a - автор публикаций, conc.likes.b - пользователь, который ставит лайки и пишет комментарии
-- публикации помечаются текстом, начинающимся с "conc.likes", чтобы их было легко найти и удалить
DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
BEGIN
    SELECT id INTO v_a FROM auth.users WHERE email = 'conc.likes.a@oldvk.local';
    IF v_a IS NULL THEN
        v_a := auth.register_user(
            'conc.likes.a@oldvk.local', 'demo_hash_a', 'Антон', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    SELECT id INTO v_b FROM auth.users WHERE email = 'conc.likes.b@oldvk.local';
    IF v_b IS NULL THEN
        v_b := auth.register_user(
            'conc.likes.b@oldvk.local', 'demo_hash_b', 'Борис', 'Гонкин', NULL, 'Пермь', NULL
        );
    END IF;

    -- удаление прошлых тестовых публикаций, их комментарии и лайки удаляются каскадно
    DELETE FROM content.posts
    WHERE author_id = v_a
      AND body LIKE 'conc.likes%';

    -- по одной публикации на каждый сценарий
    PERFORM content.create_post(v_a, 'conc.likes сценарий 1, одновременный лайк');
    PERFORM content.create_post(v_a, 'conc.likes сценарий 2.1, удаление раньше комментария');
    PERFORM content.create_post(v_a, 'conc.likes сценарий 2.2, комментарий раньше удаления');
    PERFORM content.create_post(v_a, 'conc.likes сценарий 2.3, удаление раньше лайка');
END;
$$;

-- просмотр подготовленных id пользователей и публикаций
-- ожидается 2 пользователя и 4 публикации без комментариев и лайков
SELECT
    p.id AS post_id,
    p.author_id,
    p.body,
    (SELECT COUNT(*) FROM content.comments AS c WHERE c.post_id = p.id) AS comments_count,
    content.get_post_likes_count(p.id) AS likes_count
FROM content.posts AS p
WHERE p.author_id = (SELECT id FROM auth.users WHERE email = 'conc.likes.a@oldvk.local')
  AND p.body LIKE 'conc.likes%'
ORDER BY p.id;


-- сценарий 1 - одновременный лайк одной публикации от одного пользователя (R2-BR-05, pk_post_likes)

-- шаг 1.1 (вкладка A) - начать транзакцию и поставить лайк, но пока не делать COMMIT;
-- ожидается результат TRUE, строка лайка вставлена, но другим вкладкам пока не видна
BEGIN;
SELECT content.like_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.b@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 1, одновременный лайк'
        ORDER BY id DESC
        LIMIT 1
    )
) AS like_result_a;

-- шаг 1.2 (вкладка B) - пока вкладка A не сделала COMMIT, поставить тот же лайк от того же пользователя;
-- проверка EXISTS во вкладке B не видит незафиксированную строку вкладки A,
-- поэтому вкладка B доходит до INSERT и останавливается в ожидании на первичном ключе pk_post_likes
-- ожидается, что запрос во вкладке B не завершается и показывает выполнение
BEGIN;
SELECT content.like_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.b@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 1, одновременный лайк'
        ORDER BY id DESC
        LIMIT 1
    )
) AS like_result_b;

-- шаг 1.3 (вкладка A) - зафиксировать транзакцию;
-- сразу после этого вкладка B разблокируется и получит ошибку
-- "Пользователь уже поставил лайк этой публикации" (код 23505)
COMMIT;

-- шаг 1.4 (вкладка B) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 1.5 (любая вкладка) - проверить, что лайк поставлен ровно один раз
-- ожидается likes_count = 1 и одна строка в списке лайков от пользователя conc.likes.b
SELECT content.get_post_likes_count(
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 1, одновременный лайк'
        ORDER BY id DESC
        LIMIT 1
    )
) AS likes_count;

SELECT l.post_id, l.user_id, l.created_at
FROM content.post_likes AS l
WHERE l.post_id = (
    SELECT id FROM content.posts
    WHERE body = 'conc.likes сценарий 1, одновременный лайк'
    ORDER BY id DESC
    LIMIT 1
);


-- сценарий 2.1 - удаление публикации раньше добавления комментария (R2-BR-04, R2-BR-06, FOR UPDATE и FOR SHARE)

-- шаг 2.1.1 (вкладка A) - начать транзакцию и удалить публикацию, но пока не делать COMMIT;
-- внутри content.delete_post строка публикации блокируется через SELECT ... FOR UPDATE
-- ожидается возврат id удаленной публикации
BEGIN;
SELECT content.delete_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.a@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.1, удаление раньше комментария'
        ORDER BY id DESC
        LIMIT 1
    )
) AS deleted_post_id;

-- шаг 2.1.2 (вкладка B) - пока вкладка A не сделала COMMIT, добавить комментарий к этой же публикации;
-- внутри content.add_comment строка публикации блокируется через SELECT ... FOR SHARE,
-- а FOR SHARE несовместим с FOR UPDATE вкладки A, поэтому вкладка B останавливается в ожидании
BEGIN;
SELECT content.add_comment(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.b@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.1, удаление раньше комментария'
        ORDER BY id DESC
        LIMIT 1
    ),
    'Комментарий во время удаления публикации'
) AS comment_id_b;

-- шаг 2.1.3 (вкладка A) - зафиксировать удаление публикации;
-- сразу после этого вкладка B разблокируется, не найдет публикацию и получит ошибку
-- "Публикация не найдена" (код P0002), поэтому комментарий к удаленной публикации не появится
COMMIT;

-- шаг 2.1.4 (вкладка B) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 2.1.5 (любая вкладка) - проверить результат
-- ожидается posts_count = 0 и comments_count = 0
SELECT
    (
        SELECT COUNT(*) FROM content.posts
        WHERE body = 'conc.likes сценарий 2.1, удаление раньше комментария'
    ) AS posts_count,
    (
        SELECT COUNT(*) FROM content.comments
        WHERE body = 'Комментарий во время удаления публикации'
    ) AS comments_count;


-- сценарий 2.2 - добавление комментария раньше удаления публикации (R2-BR-06, FOR SHARE и FOR UPDATE)

-- шаг 2.2.1 (вкладка B) - начать транзакцию и добавить комментарий, но пока не делать COMMIT;
-- строка публикации блокируется через FOR SHARE до конца транзакции
-- ожидается возврат id нового комментария
BEGIN;
SELECT content.add_comment(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.b@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.2, комментарий раньше удаления'
        ORDER BY id DESC
        LIMIT 1
    ),
    'Комментарий до удаления публикации'
) AS comment_id_b;

-- шаг 2.2.2 (вкладка A) - пока вкладка B не сделала COMMIT, удалить эту же публикацию;
-- блокировка FOR UPDATE в content.delete_post ждет снятия блокировки FOR SHARE вкладки B,
-- поэтому вкладка A останавливается в ожидании
BEGIN;
SELECT content.delete_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.a@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.2, комментарий раньше удаления'
        ORDER BY id DESC
        LIMIT 1
    )
) AS deleted_post_id;

-- шаг 2.2.3 (вкладка B) - зафиксировать комментарий;
-- сразу после этого вкладка A разблокируется, удалит публикацию и вернет ее id,
-- а комментарий удалится вместе с публикацией по ON DELETE CASCADE
COMMIT;

-- шаг 2.2.4 (вкладка A) - зафиксировать удаление публикации
COMMIT;

-- шаг 2.2.5 (любая вкладка) - проверить результат
-- ожидается posts_count = 0 и comments_count = 0, комментарий не остался без публикации
SELECT
    (
        SELECT COUNT(*) FROM content.posts
        WHERE body = 'conc.likes сценарий 2.2, комментарий раньше удаления'
    ) AS posts_count,
    (
        SELECT COUNT(*) FROM content.comments
        WHERE body = 'Комментарий до удаления публикации'
    ) AS comments_count;


-- сценарий 2.3 - удаление публикации раньше постановки лайка (R2-BR-06, FOR UPDATE и FOR SHARE)

-- шаг 2.3.1 (вкладка A) - начать транзакцию и удалить публикацию, но пока не делать COMMIT;
-- ожидается возврат id удаленной публикации
BEGIN;
SELECT content.delete_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.a@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.3, удаление раньше лайка'
        ORDER BY id DESC
        LIMIT 1
    )
) AS deleted_post_id;

-- шаг 2.3.2 (вкладка B) - пока вкладка A не сделала COMMIT, поставить лайк этой же публикации;
-- блокировка FOR SHARE в content.like_post ждет снятия блокировки FOR UPDATE вкладки A,
-- поэтому вкладка B останавливается в ожидании
BEGIN;
SELECT content.like_post(
    (SELECT id FROM auth.users WHERE email = 'conc.likes.b@oldvk.local'),
    (
        SELECT id FROM content.posts
        WHERE body = 'conc.likes сценарий 2.3, удаление раньше лайка'
        ORDER BY id DESC
        LIMIT 1
    )
) AS like_result_b;

-- шаг 2.3.3 (вкладка A) - зафиксировать удаление публикации;
-- сразу после этого вкладка B разблокируется и получит ошибку "Публикация не найдена" (код P0002),
-- а не системную ошибку внешнего ключа
COMMIT;

-- шаг 2.3.4 (вкладка B) - закрыть откатившуюся транзакцию после ошибки
ROLLBACK;

-- шаг 2.3.5 (любая вкладка) - проверить результат
-- ожидается posts_count = 0
SELECT COUNT(*) AS posts_count
FROM content.posts
WHERE body = 'conc.likes сценарий 2.3, удаление раньше лайка';


-- очистка тестовых данных после демонстрации (вкладка A)
-- удаление тестовых публикаций убирает их комментарии и лайки каскадно
-- затем удаляются профили и тестовые пользователи, потому что на auth.users стоит ON DELETE RESTRICT
BEGIN;

DELETE FROM content.posts
WHERE author_id = (SELECT id FROM auth.users WHERE email = 'conc.likes.a@oldvk.local')
  AND body LIKE 'conc.likes%';

DELETE FROM social.profiles
WHERE user_id IN (
    SELECT id FROM auth.users
    WHERE email IN ('conc.likes.a@oldvk.local', 'conc.likes.b@oldvk.local')
);

DELETE FROM auth.users
WHERE email IN ('conc.likes.a@oldvk.local', 'conc.likes.b@oldvk.local');

COMMIT;

-- проверка очистки
-- ожидается posts_count = 0, comments_count = 0, likes_count = 0, users_count = 0
SELECT
    (SELECT COUNT(*) FROM content.posts WHERE body LIKE 'conc.likes%') AS posts_count,
    (SELECT COUNT(*) FROM content.comments WHERE body LIKE 'Комментарий%публикации') AS comments_count,
    (
        SELECT COUNT(*) FROM content.post_likes AS l
        WHERE NOT EXISTS (SELECT 1 FROM content.posts AS p WHERE p.id = l.post_id)
    ) AS likes_count,
    (
        SELECT COUNT(*) FROM auth.users
        WHERE email IN ('conc.likes.a@oldvk.local', 'conc.likes.b@oldvk.local')
    ) AS users_count;
