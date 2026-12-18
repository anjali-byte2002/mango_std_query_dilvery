-- =====================================================================
-- VITALS standardization - final Snowflake query
-- Target  : columns of MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.VITALS
--           (NDID, ENCOUNTERID, VITALID, VITAL_DATE, VITAL_NAME, VITAL_CODE,
--            VITAL_CODING_SYSTEM, VITAL_RESULT, VITAL_UNIT, ENC_DATE)
--           std values are written under the gold names; gold ID not produced.
-- Source  : BRONZE.RGD_UDM_SILVER.VITALS (raw columns)
--           row set = BRONZE.RGD_GOLD_AD.VITALS (gold cohort, via SOURCE_UDM_INC_ID)
-- Lookup  : UDM.SEMANTICS.VITALS_LOINC
--
-- Lineage (verified 2026-12-18, all 10,009,520 rows):
--   MANGO gold VITALS = BRONZE.RGD_GOLD_AD.VITALS (identical)
--                     = silver VITAL_NAME_STD / VITAL_CODE_STD /
--                       VITAL_CODING_SYSTEM_STD / VITAL_RESULT_STD / VITAL_UNIT_STD
--
-- Logic = provided queries (CSV V1 version), MySQL -> Snowflake:
--   Step 1  name / code / coding system via VITALS_LOINC (CSV version; the
--           extra 'Blood pressure (Split Required)' rule in the chat version is
--           kept but no longer fires - the lookup has no such value now).
--   Step 2  BP split: NOT used - combined BP names now map to 'NS' in the
--           lookup; systolic/diastolic come from EHRs that send them separately.
--   Step 3  result + unit standardization (height ft/in/cm, weight g/kg, units).
--           Lookbehind/lookahead (?<=') (?=/) replaced by capture groups.
--   Step 3b head / waist circumference cm -> in.
--   Step 2a combined-BP names -> result 'NS', unit 'NS'.
--   Rows with no vital name keep result/unit NULL (as gold: std only ran on named rows).
-- Read-only SELECT.
-- =====================================================================
WITH lkp AS (
    SELECT
        LOWER(TRIM(vital_name))                         AS k,
        ANY_VALUE(vital_name_std)                       AS vital_name_std,
        ANY_VALUE(vital_code_std)                       AS vital_code_std,
        ANY_VALUE(vital_coding_system_std)              AS vital_coding_system_std
    FROM UDM.SEMANTICS.VITALS_LOINC
    GROUP BY 1                                          -- 1 row per name (no dups today)
),

src AS (
    SELECT
        s.ndid,
        s.eid,
        s.vital_id,
        s.vital_date,
        s.enc_date,
        s.vital_name,
        s.vital_result,
        s.vital_unit,
        l.vital_name_std                                AS lkp_name,
        l.vital_code_std                                AS lkp_code,
        l.vital_coding_system_std                       AS lkp_system
    FROM BRONZE.RGD_GOLD_AD.VITALS r
    JOIN BRONZE.RGD_UDM_SILVER.VITALS s
      ON s.udm_inc_id = r.source_udm_inc_id
    LEFT JOIN lkp l
      ON LOWER(REPLACE(TRIM(s.vital_name), ':', '')) = l.k
),

-- STEP 1: name / code / coding system
step1 AS (
    SELECT
        src.*,
        CASE
            WHEN vital_name IS NULL OR TRIM(vital_name) = ''        THEN NULL
            WHEN lkp_name = 'Blood pressure (Split Required)'
             AND NOT REGEXP_LIKE(REGEXP_REPLACE(REGEXP_REPLACE(vital_result, '<[^>]*>', ''), '[^0-9/]', ''),
                                 '[0-9]+/[0-9]+')                    THEN 'NS'
            WHEN lkp_name IS NOT NULL                               THEN lkp_name
            ELSE 'NS'
        END                                                         AS name_std,
        CASE
            WHEN vital_name IS NULL OR TRIM(vital_name) = ''        THEN NULL
            WHEN lkp_code IS NOT NULL                               THEN lkp_code
            ELSE 'NS'
        END                                                         AS code_std,
        CASE
            WHEN vital_name IS NULL OR TRIM(vital_name) = ''        THEN NULL
            WHEN lkp_system IS NOT NULL                             THEN lkp_system
            ELSE 'NS'
        END                                                         AS system_std
    FROM src
),

-- STEP 3 prep: clean / parse result
parsed AS (
    SELECT
        step1.*,
        TRIM(LOWER(REGEXP_REPLACE(
            REPLACE(REPLACE(vital_result, '&apos;', ''''), '&quot;', '"'),
            '<[^>]*>', '')))                                        AS cleaned_result,
        REGEXP_REPLACE(
            REPLACE(
                REGEXP_REPLACE(
                    REGEXP_REPLACE(
                        TRIM(LOWER(REGEXP_REPLACE(
                            REPLACE(REPLACE(vital_result, '&apos;', ''''), '&quot;', '"'),
                            '<[^>]*>', ''))),
                        'feet|foot|ft', ''''),
                    'inches|inch|in', '"'),
                '''''', '"'),
            '\\s+', '')                                             AS nh,      -- normalized height
        TRY_TO_DOUBLE(NULLIF(REGEXP_SUBSTR(
            REGEXP_REPLACE(LOWER(REGEXP_REPLACE(vital_result, '<[^>]*>', '')), '[^0-9.]', ''),
            '[0-9]+(\\.[0-9]+)?'), ''))                             AS val
    FROM step1
),

-- STEP 3: result + unit standardization
step3 AS (
    SELECT
        parsed.*,
        CASE
            -- 1. ft + in (incl. decimal inches)
            WHEN name_std = 'Body height'
             AND REGEXP_LIKE(nh, '[0-9]+''[0-9]+(\\.[0-9]+)?"?')
                THEN TO_VARCHAR(TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '^[0-9]+')) * 12
                              + TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '''([0-9]+(\\.[0-9]+)?)', 1, 1, 'e', 1)))
            -- 2. ft + fraction (4'9 1/2")
            WHEN name_std = 'Body height'
             AND REGEXP_INSTR(nh, '^[0-9]+''[0-9]+[0-9]*/[0-9]+') > 0
                THEN TO_VARCHAR(TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '^[0-9]+')) * 12
                              + TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '''([0-9]+)', 1, 1, 'e', 1))
                              + TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '([0-9]+)/', 1, 1, 'e', 1))
                              / TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '/([0-9]+)', 1, 1, 'e', 1)))
            -- 3. feet only (5')
            WHEN name_std = 'Body height' AND REGEXP_LIKE(nh, '[0-9]+''')
                THEN TO_VARCHAR(TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '[0-9]+')) * 12)
            -- 4. inches only (66")
            WHEN name_std = 'Body height' AND REGEXP_LIKE(nh, '[0-9]+(\\.[0-9]+)?"')
                THEN TO_VARCHAR(TRY_TO_DOUBLE(REGEXP_SUBSTR(nh, '[0-9]+(\\.[0-9]+)?')))
            -- 5. bare number 100-250 -> cm
            WHEN name_std = 'Body height' AND REGEXP_LIKE(nh, '[0-9]+(\\.[0-9]+)?')
             AND TRY_TO_DOUBLE(nh) BETWEEN 100 AND 250
                THEN TO_VARCHAR(ROUND(TRY_TO_DOUBLE(nh) / 2.54, 2))
            -- height cm -> in
            WHEN name_std = 'Body height'
             AND (LOWER(TRIM(vital_unit)) = 'cm' OR LOWER(vital_name) LIKE '%cm%')
                THEN TO_VARCHAR(ROUND(val / 2.54, 2))
            -- height, no unit, assume cm
            WHEN name_std = 'Body height'
             AND (TRIM(vital_unit) = '' OR vital_unit IS NULL) AND val BETWEEN 100 AND 250
                THEN TO_VARCHAR(ROUND(val / 2.54, 2))
            -- weight g -> lb
            WHEN name_std = 'Body weight' AND (LOWER(vital_unit) = 'g' OR val > 1000)
                THEN TO_VARCHAR(ROUND(val / 453.59237, 2))
            -- weight kg -> lb
            WHEN name_std = 'Body weight'
             AND (LOWER(vital_unit) = 'kg' OR LOWER(vital_result) LIKE '%kg%' OR val < 80)
                THEN TO_VARCHAR(ROUND(val * 2.20462, 2))
            WHEN name_std = 'Blood pressure (Split Required)'           THEN 'NS'
            ELSE TO_VARCHAR(val)
        END                                                         AS result_std,
        CASE
            WHEN name_std = 'Body weight'
             AND (vital_unit IN ('g', 'kg', '[lb_av]') OR val > 1000
                  OR LOWER(vital_result) LIKE '%kg%' OR val < 80)       THEN 'lb'
            WHEN name_std = 'Body weight'
             AND (TRIM(vital_unit) = '' OR vital_unit IS NULL) AND val BETWEEN 150 AND 500
                                                                        THEN 'lb'
            WHEN name_std = 'Weight-for-length Per age and sex'
             AND vital_unit = '{percentile}'                            THEN 'percentile'
            WHEN name_std = 'Body height'
             AND (vital_unit IN ('[in_i]', 'cm') OR LOWER(vital_name) LIKE '%cm%')
                                                                        THEN 'in'
            WHEN name_std = 'Body height'
             AND REGEXP_INSTR(cleaned_result, '(''|ft|in|")') > 0       THEN 'in'
            WHEN name_std = 'Body height'
             AND (TRIM(vital_unit) = '' OR vital_unit IS NULL) AND val BETWEEN 100 AND 250
                                                                        THEN 'in'
            WHEN name_std IN ('Diastolic blood pressure', 'Systolic blood pressure')
                                                                        THEN 'mmHg'
            WHEN name_std = 'Body temperature' AND vital_unit IN ('[degF]', 'F')
                                                                        THEN '°F'
            WHEN name_std = 'Heart rate'                                THEN 'bpm'
            WHEN name_std = 'Respiratory rate'                          THEN 'breaths/min'
            WHEN name_std = 'Body surface area' AND vital_unit = 'm2'   THEN 'm²'
            WHEN name_std = 'Inhaled oxygen flow rate'                  THEN 'L/min'
            WHEN name_std = 'Inhaled oxygen concentration' AND vital_unit = '%'
                                                                        THEN '%'
            WHEN name_std = 'Oxygen saturation in Arterial blood by Pulse oximetry'
             AND vital_unit = '%'                                       THEN '%'
            ELSE vital_unit
        END                                                         AS unit_std
    FROM parsed
)

-- FINAL: gold columns only; steps 3b (circumference) and 2a (combined BP) applied last
SELECT
    ndid,
    eid                                                             AS encounterid,
    vital_id                                                        AS vitalid,
    vital_date,
    name_std                                                        AS vital_name,
    code_std                                                        AS vital_code,
    system_std                                                      AS vital_coding_system,
    CASE
        WHEN name_std IS NULL                                       THEN NULL   -- no vital name: not standardized
        WHEN vital_name IN ('Blood pressure (BP)', 'Blood pressure, sitting', 'Blood pressure, standing',
                            'Blood pressure, supine', 'BP', 'BP - Lying', 'BP - Sitting', 'BP - Standing',
                            'BP sitting', 'BP standing', 'BP supine', 'BP-Treatment', 'BP:',
                            'Diastolic BP:', 'Repeat blood pressure', 'Repeat BP', 'Systolic BP:')
                                                                    THEN 'NS'
        WHEN vital_name IN ('VITALS.HEADCIRCUMFERENCE', 'VITALS.WAISTCIRCUMFERENCE') AND vital_unit = 'cm'
                                                                    THEN TO_VARCHAR(ROUND(TRY_TO_DOUBLE(vital_result) / 2.54, 2))
        ELSE result_std
    END                                                             AS vital_result,
    CASE
        WHEN name_std IS NULL                                       THEN NULL   -- no vital name: not standardized
        WHEN vital_name IN ('Blood pressure (BP)', 'Blood pressure, sitting', 'Blood pressure, standing',
                            'Blood pressure, supine', 'BP', 'BP - Lying', 'BP - Sitting', 'BP - Standing',
                            'BP sitting', 'BP standing', 'BP supine', 'BP-Treatment', 'BP:',
                            'Diastolic BP:', 'Repeat blood pressure', 'Repeat BP', 'Systolic BP:')
                                                                    THEN 'NS'
        WHEN vital_name IN ('VITALS.HEADCIRCUMFERENCE', 'VITALS.WAISTCIRCUMFERENCE') AND vital_unit = 'cm'
                                                                    THEN 'in'
        ELSE unit_std
    END                                                             AS vital_unit,
    enc_date
FROM step3;
