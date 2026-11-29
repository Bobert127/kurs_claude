CREATE OR REPLACE FUNCTION fn_ma_wniosek_kp_tego_dnia(
    p_prac_id         IN KP_RCP_WORKTIME_EVENT_REQUESTS.prac_id%TYPE,
    p_start_date_time IN KP_RCP_WORKTIME_EVENT_REQUESTS.start_date_time%TYPE,
    p_id              IN KP_RCP_WORKTIME_EVENT_REQUESTS.id%TYPE
) RETURN NUMBER
IS
    PRAGMA AUTONOMOUS_TRANSACTION;
    v_count NUMBER;
BEGIN
    SELECT COUNT(*)
    INTO v_count
    FROM KP_RCP_WORKTIME_EVENT_REQUESTS kp
    WHERE kp.prac_id = p_prac_id
      AND kp.wtet_id = 16
      AND TRUNC(kp.start_date_time) = TRUNC(p_start_date_time)
      AND (p_id IS NULL OR kp.id <> p_id);

    RETURN CASE WHEN v_count > 0 THEN 1 ELSE 0 END;
END;
/

CREATE OR REPLACE TRIGGER trg_check_workday_breastfed
BEFORE INSERT OR UPDATE ON KP_RCP_WORKTIME_EVENT_REQUESTS
FOR EACH ROW
DECLARE
    v_czas_nom nt_kp_kdr_kalendarze_prac.czas_nom%TYPE;
    v_norma    NUMBER;
    v_diff_sec NUMBER;
    v_ilosc_kp NUMBER;
BEGIN
    IF :NEW.wtet_id = 16 THEN

        SELECT k.czas_nom
        INTO v_czas_nom
        FROM nt_kp_kdr_kalendarze_prac k
        WHERE k.prac_id = :NEW.prac_id
          AND TRUNC(k.dzien_mies) = TRUNC(:NEW.start_date_time);

        SELECT CASE WHEN oa.id = 59 THEN 2
                    WHEN oa.id = 7  THEN 1
               END norma
        INTO v_norma
        FROM KP_KDR_EMPL_DECLARATIONS o,
             KP_KDR_EMPL_DECL_PERIODS oo,
             KP_SLO_DECLARATION_ANSWERS oa
        WHERE o.decl_id = 1
          AND oo.edec_id = o.id
          AND oo.dean_id = oa.id
          AND oo.date_from <= TRUNC(:NEW.start_date_time)
          AND (oo.date_to IS NULL OR oo.date_to >= TRUNC(:NEW.start_date_time))
          AND o.prac_id = :NEW.prac_id;

        v_ilosc_kp := fn_ma_wniosek_kp_tego_dnia(:NEW.prac_id, :NEW.start_date_time, :NEW.id);

        v_diff_sec := (:NEW.end_date_time - :NEW.start_date_time) * 86400;

        IF v_czas_nom < 4 * 3600 AND v_norma IN (1, 2) THEN
            RAISE_APPLICATION_ERROR(-20001, 'Nie masz uprawnień do składania wniosku o karmienie piersią');
        ELSIF v_czas_nom BETWEEN 4 * 3600 AND 6 * 3600 AND v_norma = 1 AND v_diff_sec > 30 * 60 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 30 minut przerwy');
        ELSIF v_czas_nom BETWEEN 4 * 3600 AND 6 * 3600 AND v_norma = 2 AND v_diff_sec > 45 * 60 AND v_ilosc_kp = 1 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 45 minut drugiej przerwy');
        ELSIF v_czas_nom BETWEEN 4 * 3600 AND 6 * 3600 AND v_norma = 2 AND v_diff_sec > 45 * 60 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 45 minut przerwy');
        ELSIF v_czas_nom > 6 * 3600 AND v_norma = 1 AND v_diff_sec > 60 * 60 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 60 minut przerwy');
        ELSIF v_czas_nom > 6 * 3600 AND v_norma = 2 AND v_diff_sec > 90 * 60 AND v_ilosc_kp = 1 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 90 minut drugiej przerwy');
        ELSIF v_czas_nom > 6 * 3600 AND v_norma = 2 AND v_diff_sec > 90 * 60 THEN
            RAISE_APPLICATION_ERROR(-20001, 'Przysługuje ci 90 minut przerwy');
        END IF;
    END IF;
EXCEPTION
    WHEN NO_DATA_FOUND THEN
        NULL;
END;
/
