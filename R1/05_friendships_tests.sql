-- oldvk R1 - автоматические тесты заявок в друзья и дружбы (FR-06 - FR-09)
-- запускать после 01_users_profiles.sql, 02_friendships.sql,
-- users_profiles_operations.sql и friendships_operations.sql
-- весь скрипт обернут в BEGIN и ROLLBACK, поэтому после прогона в базе не остается тестовых строк

BEGIN;

-- анонимный блок DO выполняет последовательность проверок в одной транзакции
-- и останавливает скрипт при первом несовпадении ожидаемого результата
DO $$
DECLARE
    v_u1 BIGINT;
    v_u2 BIGINT;
    v_u3 BIGINT;
    v_req RECORD;
    v_req_id BIGINT;
    v_count INTEGER;
    v_status VARCHAR(20);
    v_responded_at TIMESTAMPTZ;
    v_removed BOOLEAN;
    v_err_caught BOOLEAN;
BEGIN
    -- регистрация трех отдельных тестовых пользователей, чтобы тесты не зависели от seed
    v_u1 := auth.register_user(
        'test.friends.a@oldvk.local',
        'test_hash_a',
        'Олег',
        'Тестов',
        DATE '2002-01-10',
        'Пермь',
        'Тестовый пользователь A'
    );
    v_u2 := auth.register_user(
        'test.friends.b@oldvk.local',
        'test_hash_b',
        'Ирина',
        'Тестова',
        DATE '2002-02-20',
        'Пермь',
        'Тестовый пользователь B'
    );
    v_u3 := auth.register_user(
        'test.friends.c@oldvk.local',
        'test_hash_c',
        'Максим',
        'Тестов',
        DATE '2002-03-30',
        'Пермь',
        'Тестовый пользователь C'
    );

    -- проверка 1, R1-BR-03, функция запрещает отправку заявки самому себе
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.send_friend_request(v_u1, v_u1);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-03 нарушено - функция пропустила заявку самому себе';
    END IF;
    RAISE NOTICE 'OK - R1-BR-03 функция запрещает заявку самому себе';

    -- проверка 2, R1-BR-03, ограничение ck_friend_requests_not_self блокирует прямой INSERT
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id)
        VALUES (v_u1, v_u1);
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-03 нарушено - таблица пропустила прямой INSERT самому себе';
    END IF;
    RAISE NOTICE 'OK - R1-BR-03 ограничение ck_friend_requests_not_self блокирует прямой INSERT';

    -- проверка 3, FR-06, успешная отправка заявки A->B и проверка списка активных заявок
    SELECT *
    INTO v_req
    FROM social.send_friend_request(v_u1, v_u2);

    IF v_req.id IS NULL OR v_req.status <> 'pending' THEN
        RAISE EXCEPTION 'FR-06 нарушено - ожидалась заявка со статусом pending';
    END IF;
    v_req_id := v_req.id;

    -- проверка, что у отправителя заявка видна как outgoing, у получателя как incoming, у третьего пусто
    SELECT COUNT(*) INTO v_count
    FROM social.list_friend_requests(v_u1)
    WHERE request_id = v_req_id AND direction = 'outgoing' AND other_user_id = v_u2;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'list_friend_requests не вернул исходящую заявку для отправителя';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM social.list_friend_requests(v_u2)
    WHERE request_id = v_req_id AND direction = 'incoming' AND other_user_id = v_u1;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'list_friend_requests не вернул входящую заявку для получателя';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM social.list_friend_requests(v_u3);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'list_friend_requests вернул лишние заявки для стороннего пользователя';
    END IF;
    RAISE NOTICE 'OK - FR-06 заявка создана и корректно видна в list_friend_requests';

    -- проверка 4, R1-BR-04, функция запрещает дубль активной заявки A->B
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.send_friend_request(v_u1, v_u2);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-04 нарушено - функция пропустила дубль заявки A->B';
    END IF;
    RAISE NOTICE 'OK - R1-BR-04 функция запрещает дубль активной заявки A->B';

    -- проверка 5, R1-BR-04, функция запрещает встречную активную заявку B->A
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.send_friend_request(v_u2, v_u1);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-04 нарушено - функция пропустила встречную заявку B->A';
    END IF;
    RAISE NOTICE 'OK - R1-BR-04 функция запрещает встречную заявку B->A';

    -- проверка 6, R1-BR-04, частичный уникальный индекс uq_friend_requests_active_pair
    -- блокирует и прямой дубль A->B, и прямую встречную вставку B->A
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id)
        VALUES (v_u1, v_u2);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-04 нарушено - индекс пропустил прямой дубль A->B';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id)
        VALUES (v_u2, v_u1);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-04 нарушено - индекс пропустил прямую встречную вставку B->A';
    END IF;
    RAISE NOTICE 'OK - R1-BR-04 индекс uq_friend_requests_active_pair блокирует прямой дубль и встречную заявку';

    -- проверка 7, R1-BR-05, ограничение ck_friend_requests_status запрещает произвольный статус
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id, status, responded_at)
        VALUES (v_u1, v_u3, 'blocked', CURRENT_TIMESTAMP);
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - таблица пропустила недопустимый статус';
    END IF;
    RAISE NOTICE 'OK - R1-BR-05 ограничение ck_friend_requests_status блокирует неверный статус';

    -- проверка 8, R1-BR-05, ограничение ck_friend_requests_responded_at проверяет согласованность времени ответа
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id, status, responded_at)
        VALUES (v_u1, v_u3, 'pending', CURRENT_TIMESTAMP);
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - pending заявка приняла непустой responded_at';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friend_requests (sender_id, receiver_id, status, responded_at)
        VALUES (v_u1, v_u3, 'rejected', NULL);
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - rejected заявка приняла NULL в responded_at';
    END IF;
    RAISE NOTICE 'OK - R1-BR-05 ограничение ck_friend_requests_responded_at работает корректно';

    -- проверка 9, R1-BR-06, ответить на заявку не могут ни отправитель, ни сторонний пользователь
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.respond_friend_request(v_req_id, v_u1, TRUE);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-06 нарушено - отправитель смог принять свою заявку';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.respond_friend_request(v_req_id, v_u3, FALSE);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-06 нарушено - сторонний пользователь смог отклонить заявку';
    END IF;

    -- отменить заявку не могут ни получатель, ни сторонний пользователь
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.cancel_friend_request(v_req_id, v_u2);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-06 нарушено - получатель смог отменить чужую заявку';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.cancel_friend_request(v_req_id, v_u3);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-06 нарушено - сторонний пользователь смог отменить заявку';
    END IF;
    RAISE NOTICE 'OK - R1-BR-06 права на принятие, отклонение и отмену заявки соблюдаются';

    -- проверка 10, R1-BR-05 и R1-BR-04, отклонение заявки, запрет повторной обработки и новая заявка после отказа
    SELECT *
    INTO v_req
    FROM social.respond_friend_request(v_req_id, v_u2, FALSE);

    IF v_req.status <> 'rejected' OR v_req.responded_at IS NULL THEN
        RAISE EXCEPTION 'отклонение заявки не обновило статус или responded_at';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.respond_friend_request(v_req_id, v_u2, TRUE);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - удалось повторно обработать отклоненную заявку';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.cancel_friend_request(v_req_id, v_u1);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - удалось отменить уже отклоненную заявку';
    END IF;

    -- после отказа новая заявка между той же парой должна создаваться успешно
    SELECT *
    INTO v_req
    FROM social.send_friend_request(v_u1, v_u2);
    v_req_id := v_req.id;
    RAISE NOTICE 'OK - R1-BR-04 и R1-BR-05 отклонение, запрет повторного ответа и повторная заявка после rejected';

    -- проверка 11, отмена своей заявки отправителем и повторная заявка в обратную сторону после cancelled
    SELECT *
    INTO v_req
    FROM social.cancel_friend_request(v_req_id, v_u1);

    IF v_req.status <> 'cancelled' OR v_req.responded_at IS NULL THEN
        RAISE EXCEPTION 'отмена заявки не обновила статус или responded_at';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.respond_friend_request(v_req_id, v_u2, TRUE);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-05 нарушено - удалось принять отмененную заявку';
    END IF;

    -- новая заявка теперь в обратную сторону B->A
    SELECT *
    INTO v_req
    FROM social.send_friend_request(v_u2, v_u1);
    v_req_id := v_req.id;
    RAISE NOTICE 'OK - R1-BR-04 и R1-BR-05 отмена заявки и повторная отправка после cancelled';

    -- проверка 12, R1-BR-08, откат транзакции при ошибке после принятия заявки
    -- блок BEGIN ... EXCEPTION создает внутреннюю точку сохранения (savepoint),
    -- поэтому искусственная ошибка откатывает и обновление заявки, и вставку в friendships
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.respond_friend_request(v_req_id, v_u1, TRUE);
        RAISE EXCEPTION 'simulated failure' USING ERRCODE = 'P0001';
    EXCEPTION
        WHEN raise_exception THEN
            v_err_caught := TRUE;
    END;

    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'ожидаемая учебная ошибка не была перехвачена';
    END IF;

    SELECT fr.status, fr.responded_at
    INTO v_status, v_responded_at
    FROM social.friend_requests AS fr
    WHERE fr.id = v_req_id;

    SELECT COUNT(*)
    INTO v_count
    FROM social.friendships AS f
    WHERE f.user_low_id = LEAST(v_u1, v_u2)
      AND f.user_high_id = GREATEST(v_u1, v_u2);

    IF v_status <> 'pending' OR v_responded_at IS NOT NULL OR v_count <> 0 THEN
        RAISE EXCEPTION 'R1-BR-08 нарушено - после отката остались частичные изменения';
    END IF;
    RAISE NOTICE 'OK - R1-BR-08 при откате транзакции отменяются и смена статуса, и создание дружбы';

    -- проверка 13, R1-BR-08 и R1-BR-07, успешное принятие заявки и симметричный список друзей
    SELECT *
    INTO v_req
    FROM social.respond_friend_request(v_req_id, v_u1, TRUE);

    IF v_req.status <> 'accepted' OR v_req.responded_at IS NULL THEN
        RAISE EXCEPTION 'R1-BR-08 нарушено - принятая заявка не обновила статус или responded_at';
    END IF;

    SELECT COUNT(*)
    INTO v_count
    FROM social.friendships AS f
    WHERE f.user_low_id = LEAST(v_u1, v_u2)
      AND f.user_high_id = GREATEST(v_u1, v_u2);
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'R1-BR-07 нарушено - в friendships ожидалась ровно одна каноническая строка';
    END IF;

    -- список друзей должен возвращать пару симметрично для обоих участников
    SELECT COUNT(*) INTO v_count
    FROM social.list_friends(v_u1)
    WHERE friend_id = v_u2;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'list_friends не вернул друга для первого участника';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM social.list_friends(v_u2)
    WHERE friend_id = v_u1;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'list_friends не вернул друга для второго участника';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM social.list_friends(v_u3);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'list_friends вернул лишние строки для пользователя без друзей';
    END IF;

    -- после принятия активных заявок у пары не осталось
    SELECT COUNT(*) INTO v_count
    FROM social.list_friend_requests(v_u1);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'после принятия заявки осталась активная заявка в list_friend_requests';
    END IF;

    -- повторная отправка заявки уже существующему другу запрещена
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM social.send_friend_request(v_u1, v_u2);
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'удалось отправить заявку пользователю, который уже в друзьях';
    END IF;
    RAISE NOTICE 'OK - R1-BR-08 и R1-BR-07 принятие создает каноническую дружбу, список друзей симметричен';

    -- проверка 14, R1-BR-07, ограничения таблицы social.friendships при прямом INSERT
    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friendships (user_low_id, user_high_id)
        VALUES (GREATEST(v_u1, v_u3), LEAST(v_u1, v_u3));
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-07 нарушено - таблица пропустила пару с user_low_id > user_high_id';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friendships (user_low_id, user_high_id)
        VALUES (v_u3, v_u3);
    EXCEPTION
        WHEN check_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-07 нарушено - таблица пропустила пару с user_low_id = user_high_id';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        INSERT INTO social.friendships (user_low_id, user_high_id)
        VALUES (LEAST(v_u1, v_u2), GREATEST(v_u1, v_u2));
    EXCEPTION
        WHEN unique_violation THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-07 нарушено - первичный ключ пропустил дубль дружбы';
    END IF;
    RAISE NOTICE 'OK - R1-BR-07 ограничения ck_friendships_canonical_pair и pk_friendships работают корректно';

    -- проверка 15, R1-BR-09, удаление из друзей доступно только участнику связи
    v_err_caught := FALSE;
    BEGIN
        PERFORM social.remove_friend(v_u1, v_u1);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-09 нарушено - удалось удалить из друзей самого себя';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM social.remove_friend(v_u3, v_u1);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-09 нарушено - сторонний пользователь смог удалить чужую дружбу';
    END IF;

    v_removed := social.remove_friend(v_u2, v_u1);
    IF NOT v_removed THEN
        RAISE EXCEPTION 'R1-BR-09 нарушено - удаление другом не вернуло TRUE';
    END IF;

    SELECT COUNT(*) INTO v_count FROM social.list_friends(v_u1);
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'после удаления дружба осталась в list_friends';
    END IF;

    -- повторное удаление уже несуществующей связи должно вернуть ошибку
    v_err_caught := FALSE;
    BEGIN
        PERFORM social.remove_friend(v_u1, v_u2);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R1-BR-09 нарушено - повторное удаление не вернуло ошибку';
    END IF;

    -- после удаления из друзей можно снова отправить заявку
    SELECT *
    INTO v_req
    FROM social.send_friend_request(v_u1, v_u2);
    IF v_req.status <> 'pending' THEN
        RAISE EXCEPTION 'после удаления из друзей не удалось создать новую заявку';
    END IF;
    RAISE NOTICE 'OK - R1-BR-09 удаление из друзей, запрет чужого и повторного удаления, новая заявка';

    RAISE NOTICE 'OK - все 15 проверок заявок в друзья и дружбы успешно пройдены';
END;
$$;

-- откат транзакции удаляет всех тестовых пользователей и заявки, оставляя базу чистой
ROLLBACK;
