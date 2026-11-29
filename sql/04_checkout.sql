-- Called inside the circulation desk's transaction; success returns the loan ID.
CREATE OR REPLACE FUNCTION checkout_copy(p_copy_id integer, p_user_id integer, p_due_date date)
RETURNS integer LANGUAGE plpgsql AS $$
DECLARE
    new_loan_id integer;
BEGIN
    -- Hold the patron's status stable while the checkout is recorded.
    PERFORM 1 FROM library_user WHERE user_id = p_user_id AND status = 'active' FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'User % is missing or inactive', p_user_id;
    END IF;

    UPDATE copy SET status = 'checked_out'
    WHERE copy_id = p_copy_id AND status = 'available';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Copy % is missing or unavailable', p_copy_id;
    END IF;

    INSERT INTO loan (copy_id, user_id, checkout_date, due_date)
    VALUES (p_copy_id, p_user_id, CURRENT_DATE, p_due_date)
    RETURNING loan_id INTO new_loan_id;
    RETURN new_loan_id;
END;
$$;
