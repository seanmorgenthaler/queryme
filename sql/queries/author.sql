-- Books by an author in the SPL sample. A book with no copies still appears.
-- Lost, damaged and checked-out copies count toward holdings only.
SELECT i.item_id, i.title, b.isbn, count(c.copy_id) AS total_copies,
       count(c.copy_id) FILTER (WHERE c.status = 'available') AS available_copies
FROM book AS b
JOIN item AS i USING (item_id)
LEFT JOIN copy AS c ON c.item_id = b.item_id
WHERE b.author = 'Meadows, Daisy'
GROUP BY i.item_id, b.isbn
ORDER BY i.item_id;
