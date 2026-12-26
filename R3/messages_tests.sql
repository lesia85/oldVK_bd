-- oldvk R3 - автоматические тесты сообщений личных диалогов (FR-17, FR-19)
-- запускать после R3/02_messages.sql, R3/dialogs_operations.sql и R3/messages_operations.sql
-- весь скрипт обернут в BEGIN и ROLLBACK, поэтому после прогона в базе не остается тестовых строк

BEGIN;

-- временная таблица хранит id тестовых пользователей и диалогов между блоками скрипта
-- она нужна для проверки отката через SAVEPOINT, потому что SAVEPOINT нельзя выполнить внутри блока DO
CREATE TEMP TABLE tmp_messages_ids (
    name TEXT PRIMARY KEY,
    id BIGINT NOT NULL
) ON COMMIT DROP;

-- временная таблица хранит результат каждой проверки, чтобы в конце вывести их одним SELECT
CREATE TEMP TABLE tmp_messages_results (
    check_no INTEGER PRIMARY KEY,
    check_name TEXT NOT NULL,
    status TEXT NOT NULL
) ON COMMIT DROP;

-- анонимный блок DO выполняет последовательность проверок в одной транзакции
-- и останавливает скрипт при первом несовпадении ожидаемого результата
DO $$
DECLARE
    v_a BIGINT;
    v_b BIGINT;
    v_c BIGINT;
    v_d BIGINT;
    v_missing BIGINT := -1;
    v_dialog_ab BIGINT;
    v_dialog_ac BIGINT;
    v_dialog_empty BIGINT;
    v_m1 BIGINT;
    v_m2 BIGINT;
    v_m3 BIGINT;
    v_m4 BIGINT;
    v_order BIGINT[];
    v_names TEXT[];
    v_count BIGINT;
    v_err_caught BOOLEAN;
    v_state TEXT;
    v_constraint TEXT;
BEGIN
    -- регистрация отдельных тестовых пользователей, чтобы тесты не зависели от seed
    -- v_a и v_b - участники основного диалога, v_c - участник второго диалога вместе с v_a
    -- v_d - посторонний пользователь, который не участвует ни в одном тестовом диалоге
    v_a := auth.register_user(
        'test.messages.a@oldvk.local',
        'test_hash_a',
        'Олег',
        'Тестов',
        DATE '2002-01-10',
        'Пермь',
        'Первый участник тестового диалога'
    );
    v_b := auth.register_user(
        'test.messages.b@oldvk.local',
        'test_hash_b',
        'Ирина',
        'Тестова',
        DATE '2002-02-20',
        'Пермь',
        'Второй участник тестового диалога'
    );
    v_c := auth.register_user(
        'test.messages.c@oldvk.local',
        'test_hash_c',
        'Максим',
        'Тестов',
        DATE '2002-03-30',
        'Пермь',
        'Участник второго тестового диалога'
    );
    v_d := auth.register_user(
        'test.messages.d@oldvk.local',
        'test_hash_d',
        'Анна',
        'Тестова',
        DATE '2002-04-15',
        'Пермь',
        'Посторонний тестовый пользователь'
    );

    IF EXISTS (SELECT 1 FROM auth.users WHERE id = v_missing)
       OR EXISTS (SELECT 1 FROM messaging.dialogs WHERE id = v_missing) THEN
        RAISE EXCEPTION 'тест требует отсутствия фиктивного id -1';
    END IF;

    v_dialog_ab := messaging.get_or_create_dialog(v_a, v_b);
    v_dialog_ac := messaging.get_or_create_dialog(v_a, v_c);
    v_dialog_empty := messaging.get_or_create_dialog(v_b, v_c);

    INSERT INTO tmp_messages_ids (name, id)
    VALUES
        ('a', v_a),
        ('b', v_b),
        ('c', v_c),
        ('d', v_d),
        ('dialog_ab', v_dialog_ab),
        ('dialog_ac', v_dialog_ac),
        ('dialog_empty', v_dialog_empty);

    -- проверка 1, FR-17, оба участника диалога отправляют сообщения, новое сообщение непрочитанное
    v_m1 := messaging.send_message(v_a, v_dialog_ab, 'Первое сообщение');
    v_m2 := messaging.send_message(v_b, v_dialog_ab, 'Второе сообщение');
    v_m3 := messaging.send_message(v_a, v_dialog_ab, 'Третье сообщение');

    IF v_m1 IS NULL OR v_m2 IS NULL OR v_m3 IS NULL THEN
        RAISE EXCEPTION 'FR-17 нарушено - отправка сообщения не вернула id';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE id = v_m1 AND dialog_id = v_dialog_ab AND sender_id = v_a
          AND body = 'Первое сообщение' AND created_at IS NOT NULL AND read_at IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE id = v_m2 AND dialog_id = v_dialog_ab AND sender_id = v_b
          AND body = 'Второе сообщение' AND created_at IS NOT NULL AND read_at IS NULL
    ) OR NOT EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE id = v_m3 AND dialog_id = v_dialog_ab AND sender_id = v_a
          AND body = 'Третье сообщение' AND created_at IS NOT NULL AND read_at IS NULL
    ) THEN
        RAISE EXCEPTION 'FR-17 нарушено - сообщение сохранено неверно или уже отмечено прочитанным';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (1, 'FR-17 оба участника диалога отправляют сообщения, read_at пустой, created_at заполнен', 'OK');
    RAISE NOTICE 'OK - проверка 1, FR-17 оба участника диалога отправляют сообщения, read_at пустой, created_at заполнен';

    -- проверка 2, FR-19, история диалога от старых сообщений к новым с именем и фамилией отправителя
    -- внутри одной транзакции CURRENT_TIMESTAMP одинаков, поэтому порядок задает id
    SELECT array_agg(l.message_id ORDER BY l.ordinality)
    INTO v_order
    FROM messaging.list_dialog_messages(v_b, v_dialog_ab) WITH ORDINALITY AS l;

    IF v_order IS DISTINCT FROM ARRAY[v_m1, v_m2, v_m3] THEN
        RAISE EXCEPTION 'FR-19 нарушено - неверный порядок сообщений при одинаковом времени - %', v_order;
    END IF;

    -- первое сообщение получает более позднее время, поэтому должно оказаться в конце истории
    -- так проверяется, что сортировка по created_at важнее сортировки по id
    UPDATE messaging.messages
    SET created_at = created_at + INTERVAL '1 hour'
    WHERE id = v_m1;

    SELECT array_agg(l.message_id ORDER BY l.ordinality)
    INTO v_order
    FROM messaging.list_dialog_messages(v_a, v_dialog_ab) WITH ORDINALITY AS l;

    IF v_order IS DISTINCT FROM ARRAY[v_m2, v_m3, v_m1] THEN
        RAISE EXCEPTION 'FR-19 нарушено - неверный порядок сообщений по времени - %', v_order;
    END IF;

    SELECT array_agg(l.first_name || ' ' || l.last_name ORDER BY l.ordinality)
    INTO v_names
    FROM messaging.list_dialog_messages(v_a, v_dialog_ab) WITH ORDINALITY AS l;

    IF v_names IS DISTINCT FROM ARRAY['Ирина Тестова', 'Олег Тестов', 'Олег Тестов'] THEN
        RAISE EXCEPTION 'FR-19 нарушено - неверные имя и фамилия отправителей - %', v_names;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM messaging.list_dialog_messages(v_b, v_dialog_ab) AS l
        WHERE l.dialog_id <> v_dialog_ab
           OR l.body IS NULL
           OR l.created_at IS NULL
    ) THEN
        RAISE EXCEPTION 'FR-19 нарушено - в истории неверный диалог или пустые поля сообщения';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (2, 'FR-19 история диалога выводится в порядке created_at ASC, id ASC с именем и фамилией отправителя', 'OK');
    RAISE NOTICE 'OK - проверка 2, FR-19 история диалога выводится в порядке created_at ASC, id ASC с именем и фамилией отправителя';

    -- проверка 3, FR-19, история пустого диалога для участника не содержит строк
    SELECT COUNT(*) INTO v_count
    FROM messaging.list_dialog_messages(v_c, v_dialog_empty);

    IF v_count <> 0 THEN
        RAISE EXCEPTION 'FR-19 нарушено - история пустого диалога вернула строки - %', v_count;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (3, 'FR-19 история пустого диалога возвращает 0 строк для участника', 'OK');
    RAISE NOTICE 'OK - проверка 3, FR-19 история пустого диалога возвращает 0 строк для участника';

    -- проверка 4, FR-19, сообщения одного диалога не попадают в историю другого диалога
    v_m4 := messaging.send_message(v_c, v_dialog_ac, 'Сообщение во втором диалоге');

    SELECT array_agg(l.message_id ORDER BY l.ordinality)
    INTO v_order
    FROM messaging.list_dialog_messages(v_a, v_dialog_ac) WITH ORDINALITY AS l;

    IF v_order IS DISTINCT FROM ARRAY[v_m4] THEN
        RAISE EXCEPTION 'FR-19 нарушено - во втором диалоге видны чужие сообщения - %', v_order;
    END IF;

    IF EXISTS (
        SELECT 1
        FROM messaging.list_dialog_messages(v_a, v_dialog_ab) AS l
        WHERE l.message_id = v_m4
    ) THEN
        RAISE EXCEPTION 'FR-19 нарушено - сообщение второго диалога попало в историю первого';
    END IF;

    SELECT COUNT(*) INTO v_count
    FROM messaging.list_dialog_messages(v_b, v_dialog_ab);
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'FR-19 нарушено - в истории первого диалога неверное число сообщений - %', v_count;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (4, 'FR-19 сообщения одного диалога не попадают в историю другого диалога', 'OK');
    RAISE NOTICE 'OK - проверка 4, FR-19 сообщения одного диалога не попадают в историю другого диалога';

    -- проверка 5, R3-BR-03, посторонний пользователь не может отправить сообщение в чужой диалог (42501)
    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_d, v_dialog_ab, 'Сообщение постороннего пользователя');
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - посторонний пользователь отправил сообщение в чужой диалог';
    END IF;

    -- участник второго диалога тоже посторонний для первого диалога
    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_c, v_dialog_ab, 'Сообщение участника другого диалога');
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - участник другого диалога отправил сообщение в чужой диалог';
    END IF;

    SELECT COUNT(*) INTO v_count FROM messaging.messages WHERE dialog_id = v_dialog_ab;
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - после запрещенной отправки изменилось число сообщений - %', v_count;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (5, 'R3-BR-03 посторонний пользователь не может отправить сообщение через send_message (42501)', 'OK');
    RAISE NOTICE 'OK - проверка 5, R3-BR-03 посторонний пользователь не может отправить сообщение через send_message (42501)';

    -- проверка 6, R3-BR-05, посторонний пользователь не может просмотреть историю чужого диалога (42501)
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(v_d, v_dialog_ab);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-05 нарушено - посторонний пользователь просмотрел историю чужого диалога';
    END IF;

    -- v_b не участвует во втором диалоге, поэтому его история для v_b закрыта
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(v_b, v_dialog_ac);
    EXCEPTION
        WHEN insufficient_privilege THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-05 нарушено - участник другого диалога просмотрел историю чужого диалога';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (6, 'R3-BR-05 посторонний пользователь не может просмотреть историю диалога (42501)', 'OK');
    RAISE NOTICE 'OK - проверка 6, R3-BR-05 посторонний пользователь не может просмотреть историю диалога (42501)';

    -- проверка 7, R3-BR-04, пустой текст, текст из пробельных символов и NULL отклоняются (22023)
    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_a, v_dialog_ab, '');
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - пустое сообщение не отклонено';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_b, v_dialog_ab, E' \t\n\r ');
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - сообщение из пробелов, табов и переводов строк не отклонено';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_a, v_dialog_ab, NULL);
    EXCEPTION
        WHEN invalid_parameter_value THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - сообщение с текстом NULL не отклонено';
    END IF;

    SELECT COUNT(*) INTO v_count FROM messaging.messages WHERE dialog_id = v_dialog_ab;
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - после отклоненных сообщений изменилось их число - %', v_count;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (7, 'R3-BR-04 пустой текст, пробельные символы и NULL в send_message отклоняются (22023)', 'OK');
    RAISE NOTICE 'OK - проверка 7, R3-BR-04 пустой текст, пробельные символы и NULL в send_message отклоняются (22023)';

    -- проверка 8, отсутствие отправителя, пользователя или диалога отклоняется (22004)
    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(NULL, v_dialog_ab, 'Сообщение без отправителя');
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-17 нарушено - отправка без отправителя не отклонена';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_a, NULL, 'Сообщение без диалога');
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-17 нарушено - отправка без диалога не отклонена';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(NULL, v_dialog_ab);
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-19 нарушено - просмотр истории без пользователя не отклонен';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(v_a, NULL);
    EXCEPTION
        WHEN null_value_not_allowed THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-19 нарушено - просмотр истории без диалога не отклонен';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (8, 'пустой p_actor_id или p_dialog_id в send_message и list_dialog_messages отклоняется (22004)', 'OK');
    RAISE NOTICE 'OK - проверка 8, пустой p_actor_id или p_dialog_id в send_message и list_dialog_messages отклоняется (22004)';

    -- проверка 9, несуществующий пользователь или диалог отклоняется (P0002)
    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_missing, v_dialog_ab, 'Сообщение несуществующего пользователя');
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-17 нарушено - отправка от несуществующего пользователя не отклонена';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM messaging.send_message(v_a, v_missing, 'Сообщение в несуществующий диалог');
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-17 нарушено - отправка в несуществующий диалог не отклонена';
    END IF;

    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(v_missing, v_dialog_ab);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-19 нарушено - просмотр истории несуществующим пользователем не отклонен';
    END IF;

    -- для несуществующего диалога возвращается ошибка, а не пустой список
    v_err_caught := FALSE;
    BEGIN
        PERFORM * FROM messaging.list_dialog_messages(v_a, v_missing);
    EXCEPTION
        WHEN no_data_found THEN
            v_err_caught := TRUE;
    END;
    IF NOT v_err_caught THEN
        RAISE EXCEPTION 'FR-19 нарушено - просмотр истории несуществующего диалога не вернул ошибку';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (9, 'несуществующий пользователь или диалог в send_message и list_dialog_messages отклоняется (P0002)', 'OK');
    RAISE NOTICE 'OK - проверка 9, несуществующий пользователь или диалог в send_message и list_dialog_messages отклоняется (P0002)';

    -- проверка 10, R3-BR-03, триггер trg_messages_sender_member запрещает прямую вставку от постороннего (42501)
    v_state := NULL;
    BEGIN
        INSERT INTO messaging.messages (dialog_id, sender_id, body)
        VALUES (v_dialog_ab, v_d, 'Прямая вставка от постороннего пользователя');
    EXCEPTION
        WHEN insufficient_privilege THEN
            GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    END;
    IF v_state IS DISTINCT FROM '42501' THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - прямая вставка от постороннего пользователя не запрещена триггером - %', v_state;
    END IF;

    -- триггер срабатывает и при смене отправителя на постороннего пользователя
    v_state := NULL;
    BEGIN
        UPDATE messaging.messages SET sender_id = v_d WHERE id = v_m2;
    EXCEPTION
        WHEN insufficient_privilege THEN
            GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
    END;
    IF v_state IS DISTINCT FROM '42501' THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - смена отправителя на постороннего пользователя не запрещена триггером - %', v_state;
    END IF;

    IF EXISTS (SELECT 1 FROM messaging.messages WHERE sender_id = v_d) THEN
        RAISE EXCEPTION 'R3-BR-03 нарушено - после запрещенной прямой вставки осталось сообщение постороннего пользователя';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (10, 'R3-BR-03 прямая вставка и смена отправителя на постороннего запрещены триггером (42501)', 'OK');
    RAISE NOTICE 'OK - проверка 10, R3-BR-03 прямая вставка и смена отправителя на постороннего запрещены триггером (42501)';

    -- проверка 11, ограничения таблицы, пустой текст и время прочтения раньше отправки отклоняются (23514)
    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        INSERT INTO messaging.messages (dialog_id, sender_id, body)
        VALUES (v_dialog_ab, v_a, E' \t ');
    EXCEPTION
        WHEN check_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23514' OR v_constraint IS DISTINCT FROM 'ck_messages_body_not_blank' THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - прямая вставка пустого текста не запрещена ck_messages_body_not_blank - % %', v_state, v_constraint;
    END IF;

    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        INSERT INTO messaging.messages (dialog_id, sender_id, body)
        VALUES (v_dialog_ab, v_a, '');
    EXCEPTION
        WHEN check_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23514' OR v_constraint IS DISTINCT FROM 'ck_messages_body_not_blank' THEN
        RAISE EXCEPTION 'R3-BR-04 нарушено - прямая вставка пустой строки не запрещена ck_messages_body_not_blank - % %', v_state, v_constraint;
    END IF;

    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        INSERT INTO messaging.messages (dialog_id, sender_id, body, created_at, read_at)
        VALUES (v_dialog_ab, v_b, 'Сообщение с прочтением раньше отправки', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP - INTERVAL '1 minute');
    EXCEPTION
        WHEN check_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23514' OR v_constraint IS DISTINCT FROM 'ck_messages_read_at' THEN
        RAISE EXCEPTION 'ограничение нарушено - прочтение раньше отправки не запрещено ck_messages_read_at - % %', v_state, v_constraint;
    END IF;

    SELECT COUNT(*) INTO v_count FROM messaging.messages WHERE dialog_id = v_dialog_ab;
    IF v_count <> 3 THEN
        RAISE EXCEPTION 'ограничения нарушены - после запрещенных прямых вставок изменилось число сообщений - %', v_count;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (11, 'прямая вставка пустого текста или с read_at раньше created_at отклоняется (23514)', 'OK');
    RAISE NOTICE 'OK - проверка 11, прямая вставка пустого текста или с read_at раньше created_at отклоняется (23514)';

    -- проверка 12, ON DELETE RESTRICT, удаление диалога с сообщениями и пользователя, отправившего сообщения, запрещено (23503)
    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        DELETE FROM messaging.dialogs WHERE id = v_dialog_ab;
    EXCEPTION
        WHEN foreign_key_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23503' OR v_constraint IS DISTINCT FROM 'fk_messages_dialog' THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - удаление диалога с сообщениями не запрещено ключом fk_messages_dialog - % %', v_state, v_constraint;
    END IF;

    -- профиль удаляется заранее, чтобы ошибка пришла от внешнего ключа диалога или сообщения, а не профиля
    -- участник диалога всегда связан с диалогом, поэтому удаление запрещает fk_dialogs_user_low, fk_dialogs_user_high или fk_messages_sender
    DELETE FROM social.profiles WHERE user_id = v_b;

    v_state := NULL;
    v_constraint := NULL;
    BEGIN
        DELETE FROM auth.users WHERE id = v_b;
    EXCEPTION
        WHEN foreign_key_violation THEN
            GET STACKED DIAGNOSTICS
                v_state = RETURNED_SQLSTATE,
                v_constraint = CONSTRAINT_NAME;
    END;
    IF v_state IS DISTINCT FROM '23503'
        OR v_constraint NOT IN ('fk_messages_sender', 'fk_dialogs_user_low', 'fk_dialogs_user_high') THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - удаление пользователя с сообщениями не запрещено - % %', v_state, v_constraint;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM messaging.dialogs WHERE id = v_dialog_ab)
       OR NOT EXISTS (SELECT 1 FROM auth.users WHERE id = v_b)
       OR (SELECT COUNT(*) FROM messaging.messages WHERE dialog_id = v_dialog_ab) <> 3 THEN
        RAISE EXCEPTION 'ON DELETE RESTRICT нарушено - диалог, пользователь или сообщения были удалены';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (12, 'ON DELETE RESTRICT удаление диалога с сообщениями и пользователя с сообщениями запрещено (23503)', 'OK');
    RAISE NOTICE 'OK - проверка 12, ON DELETE RESTRICT удаление диалога с сообщениями и пользователя с сообщениями запрещено (23503)';
END;
$$;

-- проверка 13, откат транзакции через SAVEPOINT и ROLLBACK TO SAVEPOINT
-- запоминается число сообщений до изменений
CREATE TEMP TABLE tmp_messages_before ON COMMIT DROP AS
SELECT COUNT(*) AS messages_count
FROM messaging.messages;

SAVEPOINT sp_messages;

-- внутри точки сохранения отправляются сообщения в первый и пустой диалоги
DO $$
BEGIN
    PERFORM messaging.send_message(
        (SELECT id FROM tmp_messages_ids WHERE name = 'b'),
        (SELECT id FROM tmp_messages_ids WHERE name = 'dialog_ab'),
        'Сообщение внутри точки сохранения'
    );
    PERFORM messaging.send_message(
        (SELECT id FROM tmp_messages_ids WHERE name = 'c'),
        (SELECT id FROM tmp_messages_ids WHERE name = 'dialog_empty'),
        'Сообщение в пустой диалог внутри точки сохранения'
    );
END;
$$;

-- проверка, что внутри точки сохранения сообщения действительно добавились
DO $$
BEGIN
    IF (SELECT COUNT(*) FROM messaging.messages)
       <> (SELECT messages_count FROM tmp_messages_before) + 2 THEN
        RAISE EXCEPTION 'проверка отката невозможна - сообщения не добавились внутри точки сохранения';
    END IF;
END;
$$;

-- откат к точке сохранения отменяет оба сообщения
ROLLBACK TO SAVEPOINT sp_messages;

DO $$
BEGIN
    IF (SELECT COUNT(*) FROM messaging.messages)
       <> (SELECT messages_count FROM tmp_messages_before) THEN
        RAISE EXCEPTION 'откат нарушен - после ROLLBACK TO SAVEPOINT число сообщений изменилось';
    END IF;

    IF EXISTS (
        SELECT 1 FROM messaging.messages
        WHERE body IN (
            'Сообщение внутри точки сохранения',
            'Сообщение в пустой диалог внутри точки сохранения'
        )
    ) THEN
        RAISE EXCEPTION 'откат нарушен - после ROLLBACK TO SAVEPOINT остались сообщения из точки сохранения';
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (13, 'откат через SAVEPOINT и ROLLBACK TO SAVEPOINT убирает отправленные сообщения', 'OK');
    RAISE NOTICE 'OK - проверка 13, откат через SAVEPOINT и ROLLBACK TO SAVEPOINT убирает отправленные сообщения';
END;
$$;

-- итог всех проверок, при любой непройденной проверке скрипт останавливается с ошибкой
DO $$
DECLARE
    v_total BIGINT;
    v_ok BIGINT;
BEGIN
    SELECT COUNT(*), COUNT(*) FILTER (WHERE status = 'OK')
    INTO v_total, v_ok
    FROM tmp_messages_results;

    IF v_total <> 13 OR v_ok <> 13 THEN
        RAISE EXCEPTION 'пройдено не все проверки сообщений - всего %, успешно %', v_total, v_ok;
    END IF;

    INSERT INTO tmp_messages_results VALUES
        (14, 'итог, все 13 проверок сообщений личных диалогов успешно пройдены', 'OK');
    RAISE NOTICE 'OK - все 13 проверок сообщений личных диалогов успешно пройдены';
END;
$$;

-- вывод результата каждой проверки и итога
SELECT check_no, check_name, status
FROM tmp_messages_results
ORDER BY check_no;

-- откат транзакции удаляет всех тестовых пользователей, диалоги и сообщения, оставляя базу чистой
ROLLBACK;
