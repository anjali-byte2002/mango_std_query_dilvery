-- =====================================================================
-- DIAGNOSIS standardization - final logic for DE hand-off
-- Source : BRONZE.RGD_UDM_SILVER.DIAGNOSIS  (swap for kinsula_leq.diagnosis etc. as needed)
-- Lookups: UDM.SEMANTICS.ICD10CM_WITH_PARENT, ICD10_FIXED, ICD9CM_LOOKUP, ICD9_FIXED
-- Output : only columns present in MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.DIAGNOSIS
--          (NDID, ENCOUNTERID, ENC_DATE, DIAG_DATE, DIAG_CODE, DIAG_CODING_SYSTEM,
--           DIAG_DESC, PRIMARY_DIAGNOSIS_FLAG); std values are written under the gold names.
--          EHR_SOURCE_NAME is read as input only (needed for the primary-flag rule).
--          Gold ID is a surrogate key with no source equivalent, so it is not produced.
--
-- Fixes vs. previous queries
--  1. E/V codes found in BOTH ICD-9 and ICD-10 are resolved in a single pass
--     (no more 'Matching both ICD-9 and ICD-10' intermediate value).
--  2. E-code routing no longer depends on a dot being present:
--       a) dotted format decides      E888.9 -> ICD-9 , E88.89 -> ICD-10
--       b) else source coding-system hint (raw DIAG_CODING_SYSTEM) decides
--       c) else default ICD-10  (same outcome as current gold for 27/29 codes)
--     Previously undotted codes (e.g. E8889) fell to 'NS' and E851/E882/E892
--     were forced to ICD-9.
--  3. Lookups de-duplicated on normalized key (ICD9_FIXED has 10 dup keys) and
--     priority kept: base table first, *_FIXED second.
--  4. DIAG_CODE_STD = UPPER, trimmed, dot removed (gold had 832 lowercase rows).
--  5. Primary flag: CAST(... AS UNSIGNED) (MySQL) replaced by TRY_TO_NUMBER;
--     athenaone ordering > 0 -> 'N' (silver currently has 2..23 as 'NS').
-- =====================================================================
WITH
icd10 AS (
    SELECT k, MIN_BY(d, p) AS d
    FROM (
        SELECT UPPER(REPLACE(TRIM(diagnosis_code), '.', '')) AS k, long_description AS d, 1 AS p
        FROM UDM.SEMANTICS.ICD10CM_WITH_PARENT
        UNION ALL
        SELECT UPPER(REPLACE(TRIM(code), '.', '')), long_description, 2
        FROM UDM.SEMANTICS.ICD10_FIXED
    )
    WHERE d IS NOT NULL
    GROUP BY k
),

icd9 AS (
    SELECT k, MIN_BY(d, p) AS d
    FROM (
        SELECT UPPER(REPLACE(TRIM(diagnosis_code), '.', '')) AS k, long_description AS d, 1 AS p
        FROM UDM.SEMANTICS.ICD9CM_LOOKUP
        UNION ALL
        SELECT UPPER(REPLACE(TRIM(diagnosis_code), '.', '')), long_description, 2
        FROM UDM.SEMANTICS.ICD9_FIXED
    )
    WHERE d IS NOT NULL
    GROUP BY k
),

src AS (
    SELECT
        d.ndid,
        d.eid,
        d.enc_date,
        d.diag_date,
        d.diag_code,
        d.diag_coding_system,
        d.primary_diagnosis_flag,
        d.ehr_source_name,                          -- input only
        UPPER(TRIM(d.diag_code))                    AS code_raw,   -- keeps dot, used for format routing
        NULLIF(UPPER(REPLACE(TRIM(d.diag_code), '.', '')), '') AS code_key,
        CASE
            WHEN REGEXP_LIKE(UPPER(d.diag_coding_system), '.*(ICD[- ]?10|10[- ]?CM).*') THEN 'ICD-10'
            WHEN REGEXP_LIKE(UPPER(d.diag_coding_system), '.*(ICD[- ]?9|9[- ]?CM).*')   THEN 'ICD-9'
        END                                         AS src_sys_hint
    FROM BRONZE.RGD_UDM_SILVER.DIAGNOSIS d
),

matched AS (
    SELECT
        s.*,
        i10.d AS icd10_desc,
        i9.d  AS icd9_desc,
        CASE
            WHEN s.code_key IS NULL                                THEN NULL
            WHEN i10.d IS NOT NULL AND i9.d IS NULL                THEN 'ICD-10'
            WHEN i9.d  IS NOT NULL AND i10.d IS NULL               THEN 'ICD-9'
            WHEN i9.d  IS NULL     AND i10.d IS NULL               THEN 'NS'
            -- ---- code exists in both code sets: route ----
            -- V codes: ICD-9 V codes are <= 5 chars, ICD-10 V codes (with 7th char) are longer
            WHEN s.code_key LIKE 'V%' AND LENGTH(s.code_key) >  5  THEN 'ICD-10'
            WHEN s.code_key LIKE 'V%' AND LENGTH(s.code_key) <= 5  THEN 'ICD-9'
            -- E codes, dotted: format is unambiguous
            WHEN s.code_raw RLIKE '^E[0-9]{3}\\.[0-9]$'            THEN 'ICD-9'   -- E888.9
            WHEN s.code_raw RLIKE '^E[0-9]{2}\\.[0-9A-Z]{1,4}$'    THEN 'ICD-10'  -- E88.89
            -- undotted / other: trust source system hint, else default ICD-10
            WHEN s.src_sys_hint IS NOT NULL                        THEN s.src_sys_hint
            ELSE 'ICD-10'
        END AS diag_coding_system_std
    FROM src s
    LEFT JOIN icd10 i10 ON s.code_key = i10.k
    LEFT JOIN icd9  i9  ON s.code_key = i9.k
)

SELECT
    m.ndid,
    m.eid                                        AS encounterid,
    m.enc_date,
    m.diag_date,
    m.code_key                                   AS diag_code,
    m.diag_coding_system_std                     AS diag_coding_system,
    CASE m.diag_coding_system_std
        WHEN 'ICD-10' THEN m.icd10_desc
        WHEN 'ICD-9'  THEN m.icd9_desc
        WHEN 'NS'     THEN 'NS'
    END                                          AS diag_desc,
    CASE
        -- eCW: PrimaryCode tinyint 1/0
        WHEN LOWER(m.ehr_source_name) = 'ecw' AND TRIM(m.primary_diagnosis_flag) = '1' THEN 'Y'
        WHEN LOWER(m.ehr_source_name) = 'ecw' AND TRIM(m.primary_diagnosis_flag) = '0' THEN 'N'
        -- athenaOne: Ordering starts from 0
        WHEN LOWER(m.ehr_source_name) = 'athenaone'
             AND TRY_TO_NUMBER(TRIM(m.primary_diagnosis_flag)) = 0 THEN 'Y'
        WHEN LOWER(m.ehr_source_name) = 'athenaone'
             AND TRY_TO_NUMBER(TRIM(m.primary_diagnosis_flag)) > 0 THEN 'N'
        -- Greenway Priority / athenaPractice ListOrder: start from 1
        WHEN LOWER(m.ehr_source_name) IN ('greenway', 'athenapractice')
             AND TRY_TO_NUMBER(TRIM(m.primary_diagnosis_flag)) = 1 THEN 'Y'
        WHEN LOWER(m.ehr_source_name) IN ('greenway', 'athenapractice')
             AND TRY_TO_NUMBER(TRIM(m.primary_diagnosis_flag)) > 1 THEN 'N'
        -- general
        WHEN UPPER(TRIM(m.primary_diagnosis_flag)) = 'Y' THEN 'Y'
        WHEN UPPER(TRIM(m.primary_diagnosis_flag)) = 'N' THEN 'N'
        WHEN NULLIF(TRIM(m.primary_diagnosis_flag), '') IS NULL THEN NULL
        ELSE 'NS'
    END                                          AS primary_diagnosis_flag
FROM matched m;
