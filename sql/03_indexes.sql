-- Keep the open-loan integrity index from 01_schema.sql. This index orders
-- the open loans so the circulation desk can stop after its first page.
CREATE INDEX idx_loan_open_due ON loan (due_date, loan_id) WHERE return_date IS NULL;

-- Only the copy ID and date are needed from the loan side of the demand query.
CREATE INDEX idx_loan_checkout ON loan (checkout_date) INCLUDE (copy_id);

-- Find an author's book IDs, then fetch just the copies of those titles.
CREATE INDEX idx_book_author ON book (author);
CREATE INDEX idx_copy_item ON copy (item_id);
