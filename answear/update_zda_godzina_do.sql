DECLARE
  v_cnt_update PLS_INTEGER := 0;
  v_cnt_insert PLS_INTEGER := 0;
  v_cnt_skip   PLS_INTEGER := 0;

  v_new_from DATE;
  v_new_to   DATE;

  v_hour_from_dt DATE;
  v_hour_to_dt   DATE;

  v_split_from DATE;
  v_split_to   DATE;
  v_split_sec  NUMBER;

  v_new_id NUMBER;

  v_changed      BOOLEAN;
  v_split_needed BOOLEAN;

  v_other_cols VARCHAR2(4000);
  v_ins_sql    VARCHAR2(4000);
BEGIN
  ---------------------------------------------------------
  -- 1. Przygotowanie dynamicznego INSERT (lista kolumn KP_RCP_WORK_TIME_EVENTS
  --    poza ID, DATE_TIME_FROM, DATE_TIME_TO, SECONDS_COUNT - te ustawiamy explicite)
  ---------------------------------------------------------
  SELECT LISTAGG(column_name, ',') WITHIN GROUP (ORDER BY column_id)
    INTO v_other_cols
    FROM user_tab_columns
   WHERE table_name = 'KP_RCP_WORK_TIME_EVENTS'
     AND column_name NOT IN ('ID', 'DATE_TIME_FROM', 'DATE_TIME_TO', 'SECONDS_COUNT');

  v_ins_sql :=
    'INSERT INTO KP_RCP_WORK_TIME_EVENTS (ID, DATE_TIME_FROM, DATE_TIME_TO, SECONDS_COUNT'
    || CASE WHEN v_other_cols IS NOT NULL THEN ',' || v_other_cols ELSE '' END
    || ') SELECT :p_id, :p_from, :p_to, :p_sec'
    || CASE WHEN v_other_cols IS NOT NULL THEN ',' || v_other_cols ELSE '' END
    || ' FROM KP_RCP_WORK_TIME_EVENTS WHERE ID = :p_src_id';

  ---------------------------------------------------------
  -- 2. Pobranie zdarzen wymagajacych analizy
  --    Zrodlo A: nieobecnosci z L_ABSENCJE
  --    Zrodlo B: inne zdarzenia KP_RCP_WORK_TIME_EVENTS (WTET_ID IN (4,7,11,15,16))
  --    W obu przypadkach modyfikowane jest ZAWSZE tylko zdarzenie WTET_ID = 13
  ---------------------------------------------------------
  FOR r IN (
    SELECT
      LABS.ID              AS LABS_ID,
      TO_NUMBER(NULL)       AS OTHER_EVT_ID,
      'ABSENCJA'            AS SRC_TYPE,
      LABS.PRAC_ID,
      LABS.GODZINA_OD,
      LABS.GODZINA_DO,
      LABS.HOUR_FROM,
      LABS.HOUR_TO,
      WTET.ID              AS WTET_ID,
      WTET.DATE_TIME_FROM,
      WTET.DATE_TIME_TO
    FROM L_ABSENCJE LABS
    JOIN SL_NIEOB SNIE ON SNIE.ID = LABS.NIEOB_ID
    JOIN KP_RCP_WORK_TIME_EVENTS WTET
      ON WTET.PRAC_ID = LABS.PRAC_ID
     AND WTET.WORKDAY_DATE >= TRUNC(LABS.DATA_OD)
     AND WTET.WORKDAY_DATE <  TRUNC(LABS.DATA_OD) + 1
     AND WTET.WTET_ID = 13
    WHERE (LABS.GODZINA_OD IS NOT NULL
           OR (LABS.HOUR_FROM IS NOT NULL AND LABS.HOUR_TO IS NOT NULL))
      AND WTET.WORKDAY_DATE BETWEEN SYSDATE - 30 AND SYSDATE + 30
      AND WTET.DATE_TIME_FROM IS NOT NULL
      AND WTET.DATE_TIME_TO IS NOT NULL
      AND WTET.DATE_TIME_TO > WTET.DATE_TIME_FROM
      AND LABS.ID IN (1,7,8,10076, 10176, 10207, 10226, 10236)

    UNION ALL

    SELECT
      TO_NUMBER(NULL)       AS LABS_ID,
      OTHER.ID              AS OTHER_EVT_ID,
      'OTHER_EVENT'         AS SRC_TYPE,
      WTET.PRAC_ID,
      OTHER.DATE_TIME_FROM  AS GODZINA_OD,
      OTHER.DATE_TIME_TO    AS GODZINA_DO,
      OTHER.DATE_TIME_FROM  AS HOUR_FROM,
      OTHER.DATE_TIME_TO    AS HOUR_TO,
      WTET.ID               AS WTET_ID,
      WTET.DATE_TIME_FROM,
      WTET.DATE_TIME_TO
    FROM KP_RCP_WORK_TIME_EVENTS OTHER
    JOIN KP_RCP_WORK_TIME_EVENTS WTET
      ON WTET.PRAC_ID = OTHER.PRAC_ID
     AND WTET.WORKDAY_DATE >= TRUNC(OTHER.WORKDAY_DATE)
     AND WTET.WORKDAY_DATE <  TRUNC(OTHER.WORKDAY_DATE) + 1
     AND WTET.WTET_ID = 13
    WHERE OTHER.WTET_ID IN (4,7,11,15,16)
      AND WTET.WORKDAY_DATE BETWEEN SYSDATE - 30 AND SYSDATE + 30
      AND WTET.DATE_TIME_FROM IS NOT NULL
      AND WTET.DATE_TIME_TO IS NOT NULL
      AND WTET.DATE_TIME_TO > WTET.DATE_TIME_FROM
      AND OTHER.DATE_TIME_FROM IS NOT NULL
      AND OTHER.DATE_TIME_TO IS NOT NULL
      AND OTHER.DATE_TIME_TO > OTHER.DATE_TIME_FROM
  ) LOOP
    -----------------------------------------------------
    -- 3. Inicjalizacja
    -----------------------------------------------------
    v_new_from     := r.DATE_TIME_FROM;
    v_new_to       := r.DATE_TIME_TO;
    v_changed      := FALSE;
    v_split_needed := FALSE;

    -----------------------------------------------------
    -- 4. Nieobecnosc/zdarzenie na koncu zdarzenia WTET_ID=13
    -----------------------------------------------------
    IF r.GODZINA_OD IS NOT NULL
       AND r.GODZINA_DO IS NOT NULL
       AND TO_CHAR(r.DATE_TIME_TO, 'HH24MI') = TO_CHAR(r.GODZINA_DO, 'HH24MI')
       AND TO_CHAR(r.DATE_TIME_FROM, 'HH24MI') != TO_CHAR(r.GODZINA_OD, 'HH24MI')
    THEN
      v_new_to  := TRUNC(r.DATE_TIME_TO) + (r.GODZINA_OD - TRUNC(r.GODZINA_OD));
      v_changed := TRUE;
    END IF;

    -----------------------------------------------------
    -- 5. Nieobecnosc/zdarzenie na poczatku zdarzenia WTET_ID=13
    -----------------------------------------------------
    IF r.GODZINA_OD IS NOT NULL
       AND r.GODZINA_DO IS NOT NULL
       AND TO_CHAR(r.DATE_TIME_FROM, 'HH24MI') = TO_CHAR(r.GODZINA_OD, 'HH24MI')
       AND TO_CHAR(r.DATE_TIME_TO, 'HH24MI') != TO_CHAR(r.GODZINA_DO, 'HH24MI')
    THEN
      v_new_from := TRUNC(r.DATE_TIME_FROM) + (r.GODZINA_DO - TRUNC(r.GODZINA_DO));
      v_changed  := TRUE;
    END IF;

    -----------------------------------------------------
    -- 6. Nieobecnosc/zdarzenie wewnatrz zdarzenia WTET_ID=13 (podzial na dwa wiersze)
    -----------------------------------------------------
    IF r.HOUR_FROM IS NOT NULL
       AND r.HOUR_TO IS NOT NULL
       AND TO_CHAR(r.HOUR_FROM, 'HH24MI') > TO_CHAR(r.DATE_TIME_FROM, 'HH24MI')
       AND TO_CHAR(r.HOUR_TO, 'HH24MI') < TO_CHAR(r.DATE_TIME_TO, 'HH24MI')
    THEN
      v_hour_from_dt := TRUNC(r.DATE_TIME_FROM) + (r.HOUR_FROM - TRUNC(r.HOUR_FROM));
      v_hour_to_dt   := TRUNC(r.DATE_TIME_FROM) + (r.HOUR_TO   - TRUNC(r.HOUR_TO));

      IF v_hour_from_dt > r.DATE_TIME_FROM
         AND v_hour_to_dt < r.DATE_TIME_TO
         AND v_hour_to_dt > v_hour_from_dt
      THEN
        v_split_needed := TRUE;
        v_split_from    := v_hour_to_dt;      -- nowe zdarzenie zaczyna sie, gdzie konczy sie nieobecnosc/zdarzenie
        v_split_to      := r.DATE_TIME_TO;    -- oryginalny (niezmieniony) koniec zdarzenia
        v_split_sec     := ROUND((v_split_to - v_split_from) * 86400);
        v_new_to        := v_hour_from_dt;    -- istniejace zdarzenie przycinamy do startu nieobecnosci/zdarzenia
        v_changed       := TRUE;
      END IF;
    END IF;

    -----------------------------------------------------
    -- 7. Walidacja zakresu - jesli wynik jest nielogiczny, pomijamy caly wiersz
    -----------------------------------------------------
    IF v_changed AND v_new_to <= v_new_from THEN
      v_cnt_skip := v_cnt_skip + 1;
      DBMS_OUTPUT.PUT_LINE('POMINIETO WTET_ID=' || r.WTET_ID
        || ' LABS_ID=' || NVL(TO_CHAR(r.LABS_ID), '-')
        || ' OTHER_EVT_ID=' || NVL(TO_CHAR(r.OTHER_EVT_ID), '-')
        || ' SRC=' || r.SRC_TYPE
        || ' - nieprawidlowy zakres czasu');
      CONTINUE;
    END IF;

    -----------------------------------------------------
    -- 8. Aktualizacja zdarzenia WTET_ID=13 (tylko jesli faktycznie cos sie zmienia)
    -----------------------------------------------------
    IF v_changed THEN
      UPDATE KP_RCP_WORK_TIME_EVENTS
         SET DATE_TIME_FROM = v_new_from,
             DATE_TIME_TO   = v_new_to,
             SECONDS_COUNT  = ROUND((v_new_to - v_new_from) * 86400)
       WHERE ID = r.WTET_ID
         AND (DATE_TIME_FROM <> v_new_from OR DATE_TIME_TO <> v_new_to);

      IF SQL%ROWCOUNT > 0 THEN
        v_cnt_update := v_cnt_update + SQL%ROWCOUNT;
        DBMS_OUTPUT.PUT_LINE('Zaktualizowano WTET_ID=' || r.WTET_ID
          || ' (LABS_ID=' || NVL(TO_CHAR(r.LABS_ID), '-')
          || ', OTHER_EVT_ID=' || NVL(TO_CHAR(r.OTHER_EVT_ID), '-')
          || ', SRC=' || r.SRC_TYPE
          || ') DATE_TIME_FROM: ' || TO_CHAR(r.DATE_TIME_FROM, 'HH24:MI') || ' -> ' || TO_CHAR(v_new_from, 'HH24:MI')
          || ', DATE_TIME_TO: ' || TO_CHAR(r.DATE_TIME_TO, 'HH24:MI') || ' -> ' || TO_CHAR(v_new_to, 'HH24:MI')
          || ', SECONDS_COUNT=' || ROUND((v_new_to - v_new_from) * 86400));
      END IF;

      -----------------------------------------------------
      -- 9. Dodanie drugiej czesci zdarzenia (przy podziale)
      -----------------------------------------------------
      IF v_split_needed THEN
        v_new_id := KP_RCP_WTEV_SEQ.NEXTVAL;

        EXECUTE IMMEDIATE v_ins_sql USING v_new_id, v_split_from, v_split_to, v_split_sec, r.WTET_ID;

        v_cnt_insert := v_cnt_insert + SQL%ROWCOUNT;
        DBMS_OUTPUT.PUT_LINE('Dodano nowe zdarzenie ID=' || v_new_id
          || ' (z podzialu WTET_ID=' || r.WTET_ID
          || ', LABS_ID=' || NVL(TO_CHAR(r.LABS_ID), '-')
          || ', OTHER_EVT_ID=' || NVL(TO_CHAR(r.OTHER_EVT_ID), '-')
          || ', SRC=' || r.SRC_TYPE
          || ') DATE_TIME_FROM=' || TO_CHAR(v_split_from, 'YYYY-MM-DD HH24:MI')
          || ', DATE_TIME_TO=' || TO_CHAR(v_split_to, 'YYYY-MM-DD HH24:MI')
          || ', SECONDS_COUNT=' || v_split_sec);
      END IF;

      COMMIT;
    END IF;
  END LOOP;

  ---------------------------------------------------------
  -- 10. Podsumowanie
  ---------------------------------------------------------
  DBMS_OUTPUT.PUT_LINE('Zaktualizowano: ' || v_cnt_update);
  DBMS_OUTPUT.PUT_LINE('Dodano: ' || v_cnt_insert);
  DBMS_OUTPUT.PUT_LINE('Pominieto: ' || v_cnt_skip);
  DBMS_OUTPUT.PUT_LINE('Razem operacji: ' || (v_cnt_update + v_cnt_insert));
EXCEPTION
  WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('BLAD: ' || SQLERRM);
    RAISE;
END;
/
