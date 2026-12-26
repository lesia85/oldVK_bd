-- OldVK: R2 — лента публикаций друзей (FR-15).
-- Выполнять после 01_posts.sql и создания social.friendships.

BEGIN;

CREATE OR REPLACE FUNCTION content.get_friends_feed(
    p_user_id BIGINT
)
RETURNS TABLE (
    id BIGINT,
    author_id BIGINT,
    body TEXT,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        p.id,
        p.author_id,
        p.body,
        p.created_at,
        p.updated_at
    FROM social.friendships AS f
    JOIN content.posts AS p
      ON p.author_id = CASE
          WHEN f.user_low_id = p_user_id
          THEN f.user_high_id
          ELSE f.user_low_id
      END
    WHERE p_user_id IS NOT NULL
      AND (
          f.user_low_id = p_user_id
          OR f.user_high_id = p_user_id
      )
    ORDER BY p.created_at DESC, p.id DESC;
$$;

COMMIT;