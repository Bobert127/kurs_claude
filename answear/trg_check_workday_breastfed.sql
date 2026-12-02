CREATE OR REPLACE FUNCTION fn_ma_wniosek_kp_tego_dnia
(
    p_prac_id         IN KP_RCP_WORKTIME_EVENT_REQUESTS.prac_id%TYPE,
    p_start_date_time IN KP_RCP_WORKTIME_EVENT_REQUESTS.start_date_time%TYPE,
    p_id              IN KP_RCP_WORKTIME_EVENT_REQUESTS.id%TYPE
) RETURN NUMBER
IS
    -- Wymagane: funkcja odpytuje tabelę, na której jest trigger wierszowy
    -- (mutating table) - bez autonomicznej transakcji SELECT zwróci ORA-04091.
    PRAGMA AUTONOMOUS_TRANSACTION;

    v_count NUMBER;
BEGIN
    SELECT COUNT(*)
      INTO v_count
      FROM KP_RCP_WORKTIME_EVENT_REQUESTS kp
     WHERE kp.prac_id = p_prac_id
       AND kp.wtet_id = 16
       AND kp.start_date_time >= TRUNC(p_start_date_time)
       AND kp.start_date_time < TRUNC(p_start_date_time) + 1
       AND (p_id IS NULL OR kp.id <> p_id);

    RETURN v_count;
END;
/

CREATE OR REPLACE TRIGGER trg_check_workday_breastfed
BEFORE INSERT OR UPDATE ON KP_RCP_WORKTIME_EVENT_REQUESTS
FOR EACH ROW
DECLARE
    v_czas_nom   nt_kp_kdr_kalendarze_prac.czas_nom%TYPE;
    v_norma      NUMBER;
    v_diff_sec   NUMBER;
    v_ilosc_kp   NUMBER;
    v_limit_sec  NUMBER;
BEGIN
    -- Kontrola dotyczy tylko wniosku o karmienie piersią
    IF :NEW.wtet_id = 16 THEN

        /*
         * Walidacja przedziału czasu - musi być wykonana jako pierwsza,
         * bo kolejne zapytania używają :NEW.start_date_time w TRUNC(...).
         * Jeśli start_date_time jest NULL, te zapytania nic nie znajdą
         * i zwrócą mylący komunikat (np. "brak kalendarza") zamiast
         * czytelnej informacji o brakujących danych.
         */
        IF :NEW.start_date_time IS NULL
           OR :NEW.end_date_time IS NULL THEN
            RAISE_APPLICATION_ERROR(
                -20001,
                'Data i godzina rozpoczęcia oraz zakończenia przerwy są wymagane'
            );
        END IF;

        v_diff_sec :=
            (:NEW.end_date_time - :NEW.start_date_time) * 86400;

        IF v_diff_sec <= 0 THEN
            RAISE_APPLICATION_ERROR(
                -20001,
                'Godzina zakończenia przerwy musi być późniejsza od godziny rozpoczęcia'
            );
        END IF;

        /*
         * Pobranie nominalnego czasu pracy.
         * Przyjmuję, że czas_nom jest zapisany w sekundach.
         */
        BEGIN
            SELECT ROUND(k.czas_nom, 0)
              INTO v_czas_nom
              FROM nt_kp_kdr_kalendarze_prac k
             WHERE k.prac_id = :NEW.prac_id
               AND TRUNC(k.dzien_mies) = TRUNC(:NEW.start_date_time);
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(
                    -20002,
                    'Brak kalendarza czasu pracy dla wskazanego dnia'
                );
            WHEN TOO_MANY_ROWS THEN
                RAISE_APPLICATION_ERROR(
                    -20003,
                    'Znaleziono więcej niż jeden kalendarz czasu pracy dla wskazanego dnia'
                );
        END;

        /*
         * v_norma:
         * 1 = karmienie jednego dziecka,
         * 2 = karmienie więcej niż jednego dziecka.
         * NVL(MAX(...),0) gwarantuje jeden wiersz wyniku (brak NO_DATA_FOUND),
         * nawet gdy pracownik nie ma aktywnego oświadczenia.
         */
        SELECT NVL(
                   MAX(
                       CASE
                           WHEN oa.id = 59 THEN 2
                           WHEN oa.id = 7  THEN 1
                       END
                   ),
                   0
               )
          INTO v_norma
          FROM KP_KDR_EMPL_DECLARATIONS o
          JOIN KP_KDR_EMPL_DECL_PERIODS oo
            ON oo.edec_id = o.id
          JOIN KP_SLO_DECLARATION_ANSWERS oa
            ON oa.id = oo.dean_id
         WHERE o.decl_id = 1
           AND o.prac_id = :NEW.prac_id
           AND oo.date_from <= TRUNC(:NEW.start_date_time)
           AND (
                oo.date_to IS NULL
                OR oo.date_to >= TRUNC(:NEW.start_date_time)
           );

        IF v_norma = 0 THEN
            RAISE_APPLICATION_ERROR(
                -20001,
                'Nie masz aktywnego oświadczenia o karmieniu piersią - brak uprawnień do złożenia wniosku'
            );
        END IF;

        /*
         * Limit długości jednej przerwy.
         */
        v_limit_sec :=
            CASE v_norma
                WHEN 1 THEN 30 * 60
                WHEN 2 THEN 45 * 60
            END;

        /*
         * Liczba innych wniosków pracownika w tym samym dniu.
         */
        v_ilosc_kp := fn_ma_wniosek_kp_tego_dnia(
            :NEW.prac_id,
            :NEW.start_date_time,
            :NEW.id
        );

        /*
         * Poniżej 4 godzin pracy:
         * przerwa nie przysługuje.
         */
        IF v_czas_nom < 4 * 3600 THEN
            RAISE_APPLICATION_ERROR(
                -20001,
                'Przerwa na karmienie piersią nie przysługuje przy czasie pracy krótszym niż 4 godziny'
            );

        /*
         * Od 4 do 6 godzin włącznie:
         * przysługuje jedna przerwa.
         */
        ELSIF v_czas_nom <= 6 * 3600 THEN

            IF v_ilosc_kp >= 1 THEN
                RAISE_APPLICATION_ERROR(
                    -20001,
                    'Przy czasie pracy od 4 do 6 godzin przysługuje tylko jedna przerwa na karmienie'
                );
            END IF;

            IF v_diff_sec > v_limit_sec THEN
                IF v_norma = 1 THEN
                    RAISE_APPLICATION_ERROR(
                        -20001,
                        'Przy karmieniu jednego dziecka przerwa może trwać maksymalnie 30 minut'
                    );
                ELSE
                    RAISE_APPLICATION_ERROR(
                        -20001,
                        'Przy karmieniu więcej niż jednego dziecka przerwa może trwać maksymalnie 45 minut'
                    );
                END IF;
            END IF;

        /*
         * Powyżej 6 godzin:
         * przysługują dwie przerwy.
         */
        ELSE
            IF v_ilosc_kp >= 2 THEN
                RAISE_APPLICATION_ERROR(
                    -20001,
                    'Przy czasie pracy powyżej 6 godzin przysługują maksymalnie dwie przerwy na karmienie'
                );
            END IF;

            IF v_diff_sec > v_limit_sec THEN
                IF v_norma = 1 THEN
                    RAISE_APPLICATION_ERROR(
                        -20001,
                        'Przy karmieniu jednego dziecka każda przerwa może trwać maksymalnie 30 minut'
                    );
                ELSE
                    RAISE_APPLICATION_ERROR(
                        -20001,
                        'Przy karmieniu więcej niż jednego dziecka każda przerwa może trwać maksymalnie 45 minut'
                    );
                END IF;
            END IF;
        END IF;
    END IF;
END;
/
