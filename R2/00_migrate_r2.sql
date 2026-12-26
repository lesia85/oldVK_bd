-- OldVK R2 — установка структуры и операций поверх R1.
-- Запускать через psql из корня репозитория:
-- psql -v ON_ERROR_STOP=1 -d oldvk_test -f R2/00_migrate_r2.sql
--
-- Требования:
-- перед запуском должны существовать auth.users и social.friendships.
-- Файл не загружает seed и не запускает тесты.
-- Повторный запуск рассчитан на уже установленную структуру R2.

\set ON_ERROR_STOP on

\ir 01_posts.sql
\ir posts_operations.sql
\ir 02_comments_likes.sql
\ir comments_likes_operations.sql
\ir 03_feed.sql
