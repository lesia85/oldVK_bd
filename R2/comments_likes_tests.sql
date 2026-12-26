-- oldvk R2 - автоматические тесты комментариев и лайков публикаций (FR-13, FR-14)
-- запускать после R2/posts_operations.sql, R2/02_comments_likes.sql и R2/comments_likes_operations.sql
-- весь скрипт обернут в BEGIN и ROLLBACK, поэтому после прогона в базе не остается тестовых строк

BEGIN;

-- временная таблица хранит id тестовых пользователей и публикаций между блоками скрипта
-- она нужна для проверки отката через SAVEPOINT, потому что SAVEPOINT нельзя выполнить внутри блока DO
CREATE TEMP TABLE tmp_comments_likes_ids (
    name TEXT PRIMARY KEY,
    id BIGINT NOT NULL
) ON COMMIT DROP;

-- анонимный блок DO выполняет последовательность проверок в одной транзакции
-- и останавливает скрипт при первом несовпадении ожидаемого результата
DO $$
DECLARE
    v_owner BIGINT;
    v_u2 BIGINT;
    v_u3 BIGINT;
    v_u4 BIGINT;
    v_missing BIGINT := -1;
    v_post1 BIGINT;
    v_post2 BIGINT;
    v_c1 BIGINT;
    v_c2 BIGINT;
    v_c3 BIGINT;
    v_order BIGINT[];
    v_names TEXT[];
    v_count BIGINT;
    v_count_before BIGINT;
    v_result BOOLEAN;
    v_err_caught BOOLEAN;
    v_state TEXT;
    v_constraint TEXT;
BEGIN
    -- регистрация трех отдельных тестовых пользователей, чтобы тесты не зависели от seed
    -- v_owner - автор публикаций, v_u2 и v_u3 - авторы комментариев и лайков
    -- v_u4 нужен для проверки запрета удаления пользователя, у которого есть только лайк
    v_owner := auth.register_user(
        'test.comments.owner@oldvk.local',
        'test_hash_owner',
        'Олег',
        'Тестов',
        DATE '2002-01-10',
        'Пермь',
        'Автор тестовых публикаций'
    );
    v_u2 := auth.register_user(
        'test.comments.b@oldvk.local',
        'test_hash_b',
        'Ирина',
        'Тестова',
        DATE '2002-02-20',
        'Пермь',
        'Тестовый пользователь B'
    );
    v_u3 := auth.register_user(
        'test.comments.c@oldvk.local',
        'test_hash_c',
        'Максим',
        'Тестов',
        DATE '2002-03-30',
        'Пермь',
        'Тестовый пользователь C'
    );

    v_u4 := auth.register_user(
        'test.comments.d@oldvk.local',
        'test_hash_d',
        'Анна',
        'Тестова',
        DATE '2002-04-15',
        'Пермь',
        'Тестовый пользователь D'
    );

    IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_missing)
       OR EXISTS (SELECT 1 FROM content.posts WHERE id = v_missing) THEN
        RAISE EXCEPTION 'тест требует отсутствия фиктивного id -1';
    END IF;

    v_post1 := content.create_post(v_owner, 'Первая тестовая публикация');
    v_post2 := content.create_post(v_owner, 'Вторая тестовая публикация');

    INSERT INTO tmp_comments_likes_ids (name, id)
    VALUES
        ('owner', v_owner),
        ('u2', v_u2),
        ('u3', v_u3),
        ('post1', v_post1),
        ('post2', v_post2);

    -- проверка 1, FR-13, добавление комментариев и вывод списка от старых к новым с именем и фамилией автора
    v_c1 := content.add_comment(v_u2, v_post1, 'Первый комментарий');
    v_c2 := content.add_comment(v_u3, v_post1, 'Второй комментарий');
    v_c3 := content.add_comment(v_owner, v_post1, 'Третий комментарий');

    -- внутри одной транзакции CURRENT_TIMESTAMP одинаков, поэтому порядок задает id
    SELECT array_agg(l.comment_id ORDER BY l.ordinality)
    INTO v_order
    FROM content.list_post_comments(v_post1) WITH ORDINALITY AS l;

    IF v_order IS DISTINCT FROM ARRAY[v_c1, v_c2, v_c3] THEN
        RAISE EXCEPTION 'FR-13 нарушено - неверный порядок комментариев при одинаковом времени - %', v_order;
    END IF;

    -- первый комментарий получает более позднее время, поэтому должен оказаться в конце списка
    -- так проверяется, что сортировка по created_at важнее сортировки по id
    UPDATE content.comments
    SET created_at = created_at + INTERVAL '1 hour'
    WHERE id = v_c1;

    SELECT array_agg(l.comment_id ORDER BY l.ordinality)
    INTO v_order
    FROM content.list_post_comments(v_post1) WITH ORDINALITY AS l;

    IF v_order IS DISTINCT FROM ARRAY[v_c2, v_c3, v_c1] THEN
        RAISE EXCEPTION 'FR-13 нарушено - неверный порядок комментариев по времени - %', v_order;
    END IF;

    SELECT array_agg(l.first_name || ' ' || l.last_name ORDER BY l.ordinality)
    INTO v_names
    FROM content.list_post_comments(v_post1) WITH ORDINALITY AS l;

    IF v_names IS DISTINCT FROM ARRAY['Максим Тестов', 'Олег Тестов', 'Ирина Тестова'] THEN
        RAISE EXCEPTION 'FR-13 нарушено - неверные имя и фамилия авторов комментариев - %', v_names;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM content.list_post_comments(v_post1) AS l
        WHERE l.post_id <> v_post1
           OR l.body IS NULL
    ) THEN
        RAISE EXCEPTION 'FR-13 нарушено - в списке комментариев неверная публикация или пустой текст';
    END IF;
    RAISE NOTICE 'OK - FR-13 комментарии добавлены и выведены в порядке created_at ASC, id ASC с именем и фамилией автора';

    -- проверка 2, R2-BR-02, пустой комментарий, комментарий из пробельных символов и NULL отклоняются с кодом 22023
    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(v_u2, v_post1, '');
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-02 нарушено - пустой комментарий не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(v_u2, v_post1, E' \t\n\r ');
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-02 нарушено - комментарий из пробелов, табов и переводов строк не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(v_u2, v_post1, NULL);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-02 нарушено - комментарий NULL не отклонен';
    END IF;

    SELECT COUNT(*) INTO v_count FROM content.comments WHERE post_id = v_post1;
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'R2-BR-02 нарушено - после отклоненных комментариев изменилось их число - %', v_count;
    END IF;
    RAISE NOTICE 'OK - R2-BR-02 пустой комментарий, пробельные символы и NULL отклоняются (22023)';

    -- проверка 3, R2-BR-01 и R2-BR-04, комментарий к несуществующей публикации, от несуществующего пользователя и без actor_id
    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(v_u2, v_missing, 'Комментарий к несуществующей публикации');
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-04 нарушено - комментарий к несуществующей публикации не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(v_missing, v_post1, 'Комментарий несуществующего пользователя');
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-01 нарушено - комментарий от несуществующего пользователя не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.add_comment(NULL, v_post1, 'Комментарий без автора');
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-13 нарушено - комментарий без actor_id не отклонен';
    END IF;

    -- просмотр комментариев несуществующей публикации тоже возвращает P0002, а не пустой список
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM content.list_post_comments(v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-13 нарушено - просмотр комментариев несуществующей публикации не вернул ошибку';
    END IF;
    RAISE NOTICE 'OK - FR-13 несуществующая публикация и несуществующий автор отклоняются (P0002), отсутствие actor_id отклоняется (22004)';

    -- проверка 4, R2-BR-04, чужой комментарий не может удалить ни другой пользователь, ни автор публикации
    -- v_c2 написан пользователем v_u3
    v_err_caught := FALSE;
    BEGIN
        PERFORM content.delete_comment(v_u2, v_c2);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-04 нарушено - другой пользователь удалил чужой комментарий';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.delete_comment(v_owner, v_c2);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-04 нарушено - автор публикации удалил чужой комментарий';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM content.comments WHERE id = v_c2) THEN
        RAISE EXCEPTION 'R2-BR-04 нарушено - чужой комментарий пропал после запрещенного удаления';
    END IF;
    RAISE NOTICE 'OK - R2-BR-04 удаление чужого комментария другим пользователем и автором публикации запрещено (42501), комментарий остается';

    -- проверка 5, FR-13, автор удаляет свой комментарий, повторное удаление и удаление несуществующего дают P0002
    IF content.delete_comment(v_u3, v_c2) IS DISTINCT FROM v_c2 THEN
        RAISE EXCEPTION 'FR-13 нарушено - удаление своего комментария вернуло неверный id';
    END IF;
    IF EXISTS (SELECT 1 FROM content.comments WHERE id = v_c2) THEN
        RAISE EXCEPTION 'FR-13 нарушено - свой комментарий остался после удаления автором';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.delete_comment(v_u3, v_c2);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-13 нарушено - повторное удаление комментария не вернуло ошибку';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.delete_comment(v_u3, v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-13 нарушено - удаление несуществующего комментария не вернуло ошибку';
    END IF;

    SELECT array_agg(l.comment_id ORDER BY l.ordinality)
    INTO v_order
    FROM content.list_post_comments(v_post1) WITH ORDINALITY AS l;
    IF v_order IS DISTINCT FROM ARRAY[v_c3, v_c1] THEN
        RAISE EXCEPTION 'FR-13 нарушено - после удаления список комментариев неверный - %', v_order;
    END IF;
    RAISE NOTICE 'OK - FR-13 автор удаляет свой комментарий, повторное удаление и несуществующий комментарий дают P0002';

    -- проверка 6, FR-14, постановка лайка, подсчет и список лайков
    v_result := content.like_post(v_u2, v_post1);
    IF v_result IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FR-14 нарушено - постановка лайка не вернула TRUE';
    END IF;

    v_result := content.like_post(v_u3, v_post1);
    IF v_result IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FR-14 нарушено - постановка второго лайка не вернула TRUE';
    END IF;

    IF content.get_post_likes_count(v_post1) <> 2 THEN
        RAISE EXCEPTION 'FR-14 нарушено - ожидалось 2 лайка, получено %', content.get_post_likes_count(v_post1);
    END IF;

    SELECT array_agg(l.user_id ORDER BY l.ordinality)
    INTO v_order
    FROM content.list_post_likes(v_post1) WITH ORDINALITY AS l;
    IF v_order IS DISTINCT FROM ARRAY[v_u2, v_u3] THEN
        RAISE EXCEPTION 'FR-14 нарушено - неверный список лайков - %', v_order;
    END IF;

    SELECT array_agg(l.first_name || ' ' || l.last_name ORDER BY l.ordinality)
    INTO v_names
    FROM content.list_post_likes(v_post1) WITH ORDINALITY AS l;
    IF v_names IS DISTINCT FROM ARRAY['Ирина Тестова', 'Максим Тестов'] THEN
        RAISE EXCEPTION 'FR-14 нарушено - неверные имя и фамилия в списке лайков - %', v_names;
    END IF;

    IF content.get_post_likes_count(v_post2) <> 0 THEN
        RAISE EXCEPTION 'FR-14 нарушено - у публикации без лайков счетчик не равен 0';
    END IF;
    RAISE NOTICE 'OK - FR-14 лайк поставлен (TRUE), счетчик и список лайков верные';

    -- проверка 7, R2-BR-05, повторный лайк того же пользователя отклоняется с кодом 23505, счетчик не меняется
    v_err_caught := FALSE;
    BEGIN
        PERFORM content.like_post(v_u2, v_post1);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-05 нарушено - повторный лайк не отклонен';
    END IF;

    IF content.get_post_likes_count(v_post1) <> 2 THEN
        RAISE EXCEPTION 'R2-BR-05 нарушено - после повторного лайка счетчик изменился';
    END IF;

    -- прямой INSERT дубля тоже блокируется первичным ключом pk_post_likes
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO content.post_likes (post_id, user_id)
        VALUES (v_post1, v_u2);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R2-BR-05 нарушено - первичный ключ pk_post_likes пропустил дубль лайка';
    END IF;
    RAISE NOTICE 'OK - R2-BR-05 повторный лайк отклоняется (23505), счетчик не меняется';

    -- проверка 8, FR-14, лайк несуществующей публикации и лайк от несуществующего пользователя дают P0002
    v_err_caught := FALSE;
    BEGIN
        PERFORM content.like_post(v_u2, v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-14 нарушено - лайк несуществующей публикации не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM content.like_post(v_missing, v_post1);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-14 нарушено - лайк от несуществующего пользователя не отклонен';
    END IF;
    RAISE NOTICE 'OK - FR-14 лайк несуществующей публикации и от несуществующего пользователя отклоняется (P0002)';

    -- проверка 9, FR-14, снятие лайка возвращает TRUE, повторное снятие FALSE, после этого лайк можно поставить снова
    v_result := content.unlike_post(v_u2, v_post1);
    IF v_result IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FR-14 нарушено - снятие лайка не вернуло TRUE';
    END IF;
    IF content.get_post_likes_count(v_post1) <> 1 THEN
        RAISE EXCEPTION 'FR-14 нарушено - после снятия лайка счетчик не равен 1';
    END IF;

    v_result := content.unlike_post(v_u2, v_post1);
    IF v_result IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'FR-14 нарушено - повторное снятие лайка не вернуло FALSE';
    END IF;
    IF content.get_post_likes_count(v_post1) <> 1 THEN
        RAISE EXCEPTION 'FR-14 нарушено - повторное снятие лайка изменило счетчик';
    END IF;

    v_result := content.like_post(v_u2, v_post1);
    IF v_result IS DISTINCT FROM TRUE OR content.get_post_likes_count(v_post1) <> 2 THEN
        RAISE EXCEPTION 'FR-14 нарушено - после снятия не удалось поставить лайк снова';
    END IF;
    RAISE NOTICE 'OK - FR-14 снятие лайка (TRUE), повторное снятие (FALSE) и повторная постановка лайка';

    -- подготовка реакций второй публикации, чтобы проверить, что удаление первой их не затронет
    PERFORM content.add_comment(v_u3, v_post2, 'Комментарий ко второй публикации');
    PERFORM content.like_post(v_owner, v_post2);

    -- проверка 10, R2-BR-06, удаление публикации через content.delete_post удаляет ее комментарии и лайки
    SELECT COUNT(*) INTO v_count FROM content.comments WHERE post_id = v_post1;
    IF v_count <> 2 OR content.get_post_likes_count(v_post1) <> 2 THEN
        RAISE EXCEPTION 'R2-BR-06 нарушено - перед удалением у первой публикации неверное число реакций';
    END IF;

    IF content.delete_post(v_owner, v_post1) IS DISTINCT FROM v_post1 THEN
        RAISE EXCEPTION 'R2-BR-06 нарушено - удаление публикации вернуло неверный id';
    END IF;

    -- проверка идет в той же транзакции, в которой удалена публикация
    IF EXISTS (SELECT 1 FROM content.posts WHERE id = v_post1)
       OR EXISTS (SELECT 1 FROM content.comments WHERE post_id = v_post1)
       OR EXISTS (SELECT 1 FROM content.post_likes WHERE post_id = v_post1) THEN
        RAISE EXCEPTION 'R2-BR-06 нарушено - после удаления публикации остались ее комментарии или лайки';
    END IF;

    SELECT COUNT(*) INTO v_count FROM content.comments WHERE post_id = v_post2;
    IF v_count <> 1
       OR content.get_post_likes_count(v_post2) <> 1
       OR NOT EXISTS (SELECT 1 FROM content.posts WHERE id = v_post2) THEN
        RAISE EXCEPTION 'R2-BR-06 нарушено - удаление первой публикации затронуло реакции второй';
    END IF;
    RAISE NOTICE 'OK - R2-BR-06 удаление публикации каскадно удаляет ее комментарии и лайки, реакции другой публикации не затронуты';

    -- проверка 11, ON DELETE RESTRICT, удаление пользователя с комментарием или лайком запрещено (23001)
    -- для проверки нужны пользователи без своих публикаций, поэтому создаются две новые публикации от v_u2
    -- v_u3 оставляет комментарий, v_u4 ставит лайк, своих публикаций у них нет
    v_post1 := content.create_post(v_u2, 'Публикация для проверки комментария');
    v_post2 := content.create_post(v_u2, 'Публикация для проверки лайка');
    PERFORM content.add_comment(v_u3, v_post1, 'Комментарий для проверки удаления пользователя');
    PERFORM content.like_post(v_u4, v_post2);

    -- профиль удаляется заранее, чтобы ошибка пришла именно от внешнего ключа комментария или лайка
    DELETE FROM social.profiles WHERE user_id IN (v_u3, v_u4);

    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        DELETE FROM auth.users WHERE id = v_u3;
    EXCEPTION
        WHEN restrict_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23001' OR v_constraint IS DISTINCT FROM 'fk_comments_author' THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - удаление пользователя с комментарием не запрещено ключом fk_comments_author - % %', v_state, v_constraint;
    END IF;

    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        DELETE FROM auth.users WHERE id = v_u4;
    EXCEPTION
        WHEN restrict_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23001' OR v_constraint IS DISTINCT FROM 'fk_post_likes_user' THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - удаление пользователя с лайком не запрещено ключом fk_post_likes_user - % %', v_state, v_constraint;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_u4)
       OR NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_u3) THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - пользователь с реакцией был удален';
    END IF;
    RAISE NOTICE 'OK - ON DELETE RESTRICT удаление пользователя с комментарием или лайком запрещено (23001)';

    -- сохранение id для проверки отката через SAVEPOINT после этого блока
    UPDATE tmp_comments_likes_ids SET id = v_post2 WHERE name = 'post2';
END;
$$;

-- проверка 12, откат транзакции через SAVEPOINT и ROLLBACK TO SAVEPOINT
-- запоминается число комментариев и лайков до изменений
CREATE TEMP TABLE tmp_comments_likes_before ON COMMIT DROP AS
SELECT
    (SELECT COUNT(*) FROM content.comments) AS comments_count,
    (SELECT COUNT(*) FROM content.post_likes) AS likes_count;

SAVEPOINT sp_comments_likes;

-- внутри точки сохранения добавляются комментарий и лайк к публикации для проверки лайка
DO $$
BEGIN
    PERFORM content.add_comment(
        (SELECT id FROM tmp_comments_likes_ids WHERE name = 'u3'),
        (SELECT id FROM tmp_comments_likes_ids WHERE name = 'post2'),
        'Комментарий внутри точки сохранения'
    );
    PERFORM content.like_post(
        (SELECT id FROM tmp_comments_likes_ids WHERE name = 'u3'),
        (SELECT id FROM tmp_comments_likes_ids WHERE name = 'post2')
    );
END;
$$;

-- проверка, что внутри точки сохранения комментарий и лайк действительно добавились
DO $$
DECLARE
    v_post2 BIGINT;
BEGIN
    SELECT id INTO v_post2 FROM tmp_comments_likes_ids WHERE name = 'post2';
    IF (SELECT COUNT(*) FROM content.comments WHERE post_id = v_post2) <> 1
       OR content.get_post_likes_count(v_post2) <> 2 THEN
        RAISE EXCEPTION 'проверка отката невозможна - комментарий или лайк не добавились внутри точки сохранения';
    END IF;
END;
$$;

-- откат к точке сохранения отменяет и комментарий, и лайк
ROLLBACK TO SAVEPOINT sp_comments_likes;

DO $$
DECLARE
    v_post2 BIGINT;
    v_comments_before BIGINT;
    v_likes_before BIGINT;
    v_comments_after BIGINT;
    v_likes_after BIGINT;
BEGIN
    SELECT id INTO v_post2 FROM tmp_comments_likes_ids WHERE name = 'post2';
    SELECT comments_count, likes_count INTO v_comments_before, v_likes_before FROM tmp_comments_likes_before;
    SELECT COUNT(*) INTO v_comments_after FROM content.comments;
    SELECT COUNT(*) INTO v_likes_after FROM content.post_likes;

    IF v_comments_after <> v_comments_before OR v_likes_after <> v_likes_before THEN
        RAISE EXCEPTION 'откат нарушен - после ROLLBACK TO SAVEPOINT число комментариев или лайков изменилось';
    END IF;

    -- у публикации остается только лайк v_u4, поставленный до точки сохранения
    IF EXISTS (SELECT 1 FROM content.comments WHERE post_id = v_post2)
       OR content.get_post_likes_count(v_post2) <> 1 THEN
        RAISE EXCEPTION 'откат нарушен - после ROLLBACK TO SAVEPOINT остались комментарий или лайк';
    END IF;

    RAISE NOTICE 'OK - откат через SAVEPOINT и ROLLBACK TO SAVEPOINT убирает добавленные комментарий и лайк, счетчики возвращаются к исходным';
    RAISE NOTICE 'OK - все 12 проверок комментариев и лайков успешно пройдены';
END;
$$;

-- откат транзакции удаляет всех тестовых пользователей, публикации, комментарии и лайки, оставляя базу чистой
ROLLBACK;
