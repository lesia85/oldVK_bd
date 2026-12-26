\set ON_ERROR_STOP on

-- OldVK R3: миграция существующей базы R2.
-- Порядок учитывает зависимости между объектами.

\ir 01_dialogs.sql
\ir dialogs_operations.sql
\ir 02_messages.sql
\ir messages_operations.sql
\ir 03_read_status.sql
