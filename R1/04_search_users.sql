-- R1 — FR-04, поиск пользователей.

BEGIN;

CREATE EXTENSION IF NOT EXISTS pg_trgm;

-- Фамилия указана дважды, чтобы находить и «Иван Петров», и «Петров Иван».
CREATE INDEX IF NOT EXISTS ix_profiles_full_name_trgm
ON social.profiles
USING gin (
    (LOWER(last_name || ' ' || first_name || ' ' || last_name)) gin_trgm_ops
);

CREATE OR REPLACE FUNCTION social.search_users(
    p_query TEXT,
    p_city TEXT DEFAULT NULL,
    p_limit INTEGER DEFAULT 20,
    p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
    user_id BIGINT,
    first_name VARCHAR,
    last_name VARCHAR,
    city VARCHAR
)
LANGUAGE sql
STABLE
AS $$
    SELECT p.user_id, p.first_name, p.last_name, p.city
    FROM social.profiles p
    WHERE TRIM(p_query) <> ''
      -- Символы \, % и _ ищутся как обычный текст.
      AND LOWER(p.last_name || ' ' || p.first_name || ' ' || p.last_name)
          LIKE '%' || REPLACE(REPLACE(REPLACE(
              LOWER(REGEXP_REPLACE(TRIM(p_query), '\s+', ' ', 'g')),
              '\', '\\'), '%', '\%'), '_', '\_') || '%'
      AND (p_city IS NULL OR LOWER(p.city) = LOWER(TRIM(p_city)))
    ORDER BY p.last_name, p.first_name, p.user_id
    LIMIT p_limit OFFSET p_offset;
$$;

COMMIT;

SELECT * FROM social.search_users('иван');
SELECT * FROM social.search_users('Петров Иван');
SELECT * FROM social.search_users('соколов', 'Екатеринбург');