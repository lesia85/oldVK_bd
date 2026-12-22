-- общий скрипт запуска R1 - профили, друзья, демо-данные и тесты
-- запуск через psql из корня репозитория или из папки R1
-- psql -v ON_ERROR_STOP=1 -d oldvk_bd -f R1/00_run_all.sql
-- команда \ir работает только в psql, в pgAdmin Query Tool ее нет
-- в pgAdmin файлы открываются и выполняются вручную в том же порядке
-- 01_users_profiles.sql, 02_friendships.sql, users_profiles_operations.sql,
-- friendships_operations.sql, 03_seed.sql, 04_search_users.sql, 05_friendships_tests.sql

-- схема пользователей и профилей
\ir 01_users_profiles.sql
-- таблицы заявок в друзья и дружбы
\ir 02_friendships.sql
-- операции с профилями
\ir users_profiles_operations.sql
-- операции с заявками и дружбой
\ir friendships_operations.sql
-- демонстрационные данные
\ir 03_seed.sql
-- поиск пользователей
\ir 04_search_users.sql
-- автотесты дружбы, все тестовые строки откатываются
\ir 05_friendships_tests.sql
