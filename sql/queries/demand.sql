-- Three most-borrowed titles per medium in the last 30 calendar days.
-- Count checkout events across all copies of the title, including returns.
WITH title_demand AS (
    SELECT c.item_id, count(*) AS checkouts
    FROM loan AS l
    JOIN copy AS c USING (copy_id)
    WHERE l.checkout_date >= CURRENT_DATE - 29
      AND l.checkout_date < CURRENT_DATE + 1
    GROUP BY c.item_id
), ranked AS (
    SELECT i.media_type, i.item_id, i.title, d.checkouts,
           row_number() OVER (
               PARTITION BY i.media_type
               ORDER BY d.checkouts DESC, i.item_id
           ) AS position
    FROM title_demand AS d
    JOIN item AS i USING (item_id)
)
SELECT media_type, position, item_id, title, checkouts
FROM ranked WHERE position <= 3
ORDER BY media_type, position;
