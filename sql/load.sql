-- Each file contains at most one distinct version per business key.
CREATE OR REPLACE PROCEDURE load_sales(p_run bigint)
LANGUAGE plpgsql AS $$
DECLARE n_new int; n_changed int;
BEGIN
    CREATE TEMP TABLE valid ON COMMIT DROP AS
    SELECT t.*, CASE
        WHEN invoice_id<=0 OR line_no<=0 OR revision<=0 THEN 'invalid key or revision'
        WHEN qty<=0 OR unit_fils<0 OR discount_fils NOT BETWEEN 0 AND qty::bigint*unit_fils
            THEN 'invalid quantity, price or discount'
        WHEN d.day IS NULL OR s.store_id IS NULL OR p.sku IS NULL
             OR c.customer_id IS NULL OR m.payment_id IS NULL THEN 'unknown dimension'
        END AS reason
    FROM stage t LEFT JOIN dim_date d USING(day) LEFT JOIN dim_store s USING(store_id)
    LEFT JOIN dim_product p USING(sku) LEFT JOIN dim_customer c USING(customer_id)
    LEFT JOIN dim_payment_method m USING(payment_id);

    ANALYZE valid;
    INSERT INTO rejects SELECT p_run,row_no,reason,to_jsonb(v)-'reason'
    FROM valid v WHERE reason IS NOT NULL;

    CREATE TEMP TABLE incoming ON COMMIT DROP AS
    SELECT DISTINCT ON (invoice_id,line_no) * FROM valid
    WHERE reason IS NULL ORDER BY invoice_id,line_no,row_no;

    CREATE UNIQUE INDEX ON incoming(invoice_id,line_no);
    ANALYZE incoming;
    IF 0 < (SELECT count(*) FROM valid v JOIN incoming i USING(invoice_id,line_no)
        WHERE v.reason IS NULL AND to_jsonb(v)-'row_no' <> to_jsonb(i)-'row_no') THEN
        RAISE EXCEPTION 'competing versions in one sales file';
    END IF;

    IF 0 < (SELECT count(*) FROM incoming i JOIN fact_sales f USING(invoice_id,line_no)
        WHERE (i.day,i.store_id,i.sku,i.customer_id,i.payment_id) <>
              (f.day,f.store_id,f.sku,f.customer_id,f.payment_id)
           OR (i.revision=f.revision AND (i.qty,i.unit_fils,i.discount_fils) <>
                                        (f.qty,f.unit_fils,f.discount_fils))) THEN
        RAISE EXCEPTION 'immutable field or revision conflict';
    END IF;

    SELECT count(*) FILTER(WHERE f.invoice_id IS NULL),
           count(*) FILTER(WHERE i.revision>f.revision)
    INTO n_new,n_changed FROM incoming i LEFT JOIN fact_sales f USING(invoice_id,line_no);

    INSERT INTO fact_sales(invoice_id,line_no,day,store_id,sku,customer_id,payment_id,
                           qty,unit_fils,discount_fils,revision,run_id)
    SELECT invoice_id,line_no,day,store_id,sku,customer_id,payment_id,
           qty,unit_fils,discount_fils,revision,p_run FROM incoming
    ON CONFLICT(invoice_id,line_no) DO UPDATE SET qty=excluded.qty,
        unit_fils=excluded.unit_fils,discount_fils=excluded.discount_fils,
        revision=excluded.revision,run_id=p_run
    WHERE excluded.revision>fact_sales.revision;

    IF EXISTS (SELECT FROM fact_sales f WHERE invoice_id IN (SELECT invoice_id FROM incoming)
        GROUP BY invoice_id HAVING count(DISTINCT (day,store_id,customer_id,payment_id))>1)
    THEN RAISE EXCEPTION 'inconsistent invoice header'; END IF;

    IF EXISTS (SELECT FROM fact_returns r JOIN fact_sales f USING(invoice_id,line_no)
        WHERE f.run_id=p_run GROUP BY f.invoice_id,f.line_no
        HAVING sum(r.qty)>f.qty OR sum(r.refund_fils)>f.amount_fils)
    THEN RAISE EXCEPTION 'correction below existing refunds'; END IF;
    UPDATE etl_run SET inserted=n_new,updated=n_changed WHERE run_id=p_run;
END $$;

CREATE OR REPLACE PROCEDURE load_returns(p_run bigint)
LANGUAGE plpgsql AS $$
DECLARE r record; sale fact_sales%ROWTYPE; old_row fact_returns%ROWTYPE;
        problem text; n_new int := 0;
BEGIN
    FOR r IN SELECT * FROM stage ORDER BY row_no LOOP
        problem := NULL;
        SELECT * INTO old_row FROM fact_returns WHERE refund_id=r.refund_id;
        IF FOUND THEN
            IF (old_row.invoice_id,old_row.line_no,old_row.day,old_row.qty,old_row.refund_fils)
              <> (r.invoice_id,r.line_no,r.day,r.qty,r.refund_fils) THEN
                RAISE EXCEPTION 'refund ID conflict';
            END IF;
            CONTINUE;
        END IF;
        SELECT * INTO sale FROM fact_sales
        WHERE invoice_id=r.invoice_id AND line_no=r.line_no;
        IF NOT FOUND THEN problem := 'missing original sale';
        ELSIF r.refund_id<=0 OR r.qty<=0 OR r.refund_fils<=0 OR r.day<sale.day
          OR NOT EXISTS (SELECT FROM dim_date WHERE day=r.day)
        THEN problem := 'invalid refund';
        ELSIF (SELECT coalesce(sum(qty),0)+r.qty>sale.qty OR
                      coalesce(sum(refund_fils),0)+r.refund_fils>sale.amount_fils
               FROM fact_returns WHERE invoice_id=r.invoice_id AND line_no=r.line_no)
        THEN problem := 'refund exceeds original sale';
        END IF;
        IF problem IS NULL THEN
            INSERT INTO fact_returns VALUES
                (r.refund_id,r.invoice_id,r.line_no,r.day,r.qty,r.refund_fils,p_run);
            n_new := n_new+1;
        ELSE
            INSERT INTO rejects VALUES(p_run,r.row_no,problem,to_jsonb(r));
        END IF;
    END LOOP;
    UPDATE etl_run SET inserted=n_new WHERE run_id=p_run;
END $$;
