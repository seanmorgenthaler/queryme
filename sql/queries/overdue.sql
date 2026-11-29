-- First page for the circulation desk. The view excludes returned loans
-- and copies due today. Loan ID breaks ties between identical due dates.
SELECT loan_id, copy_id, name, title, due_date, days_overdue
FROM v_overdue_loans
ORDER BY due_date, loan_id
LIMIT 25;
