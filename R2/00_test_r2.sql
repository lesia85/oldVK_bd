-- OldVK R2 — последовательный запуск автоматических тестов.
-- Запускать через psql из корня репозитория:
-- psql -v ON_ERROR_STOP=1 -d oldvk_test -f R2/00_test_r2.sql
--
-- Перед запуском должна быть установлена R2 через 00_migrate_r2.sql.
-- Тесты используют транзакции и откатывают тестовые данные.
-- Конкурентный сценарий выполняется отдельно в двух сессиях.

\set ON_ERROR_STOP on

\ir posts_tests.sql
\ir comments_likes_tests.sql
\ir feed_tests.sql
