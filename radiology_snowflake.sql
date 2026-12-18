-- ============================================================================
-- Radiology field standardization -- Snowflake version
-- Source : BRONZE.RGD_GOLD_AD.RADIOLOGY
-- Lookups: BRONZE.TNCPA.PROCEDURECODEREFERENCE, UDM.SEMANTICS.HCPCS
-- Output : only the columns of MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.RADIOLOGY
--          (std values written under the gold names; gold ID not produced)
--
-- Converted from the MySQL/StarRocks version with the same logic:
--   * x REGEXP 'p'            -> REGEXP_INSTR(x, 'p') > 0   (unanchored search)
--   * \b word boundaries      -> (^|[^A-Za-z0-9_]) / ([^A-Za-z0-9_]|$)
--                                (Snowflake regex has no \b)
--   * (?=...) lookaheads      -> capture groups via REGEXP_SUBSTR(..., 'e', n)
--   * \s inside [...]         -> [:space:]
--   * IF                      -> IFF
--   * CONCAT_WS (skips NULLs) -> ARRAY_TO_STRING(ARRAY_CONSTRUCT_COMPACT(...))
--   * TRIM(BOTH ',' FROM x)   -> TRIM(x, ',')
--   * SUBSTRING_INDEX nth     -> SPLIT_PART
--   * GROUP_CONCAT            -> LISTAGG ... WITHIN GROUP
--   * NULL-safe views join    -> EQUAL_NULL
-- One fix: body-part rule '\bThoracic SPINE\b' was tested against
-- UPPER(study_name) and could never match; changed to 'THORACIC SPINE'
-- (this is what gold contains).
--
-- Validated 2026-12-18 (read-only): 92,487 rows = gold row count;
-- 92,486 / 92,487 rows identical to gold on modality, body part, contrast,
-- tracer and CPT. Only difference: 'HEARING IN NOISE TEST' -> 'Audio' here,
-- NULL in gold (gold predates the \bHEARING\b rule).
-- Not produced (not gold columns): cpt_code_source, extracted_codes,
-- proc_code_std, strength_views_std, laterality_std, probable_cpt_match_count,
-- matched_descriptions.
-- ============================================================================
WITH base AS (
    SELECT
        study_name,
        TRIM(ARRAY_TO_STRING(ARRAY_CONSTRUCT_COMPACT(
            IFF(REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0,
               REGEXP_REPLACE(REGEXP_SUBSTR(study_name, 'CPT\\s*[0-9]{5}'), '[^0-9]', ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0)
               AND REGEXP_INSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)') > 0,
               REGEXP_REPLACE(REGEXP_SUBSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)', 1, 1), '[^0-9]', ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0),
               NULLIF(REGEXP_REPLACE(REGEXP_SUBSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)', 1, 2), '[^0-9]', ''), ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0),
               NULLIF(REGEXP_REPLACE(REGEXP_SUBSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)', 1, 3), '[^0-9]', ''), ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0),
               NULLIF(REGEXP_REPLACE(REGEXP_SUBSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)', 1, 4), '[^0-9]', ''), ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^A-Za-z0-9_])CPT\\s*[0-9]{5}([^A-Za-z0-9_]|$)') > 0),
               NULLIF(REGEXP_REPLACE(REGEXP_SUBSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)', 1, 5), '[^0-9]', ''), ''),
               NULL),
            IFF(NOT (REGEXP_INSTR(study_name, '(^|[^0-9])[0-9]{5}([^0-9]|$)') > 0)
               AND REGEXP_INSTR(study_name, '[A-Za-z]+[0-9]{6,}') > 0,
               REGEXP_SUBSTR(study_name, '[A-Za-z]+[0-9]{6,}'),
               NULL),
            NULLIF(REGEXP_SUBSTR(study_name, '(^|[^A-Za-z0-9_])([A-Za-z][0-9]{4})([^A-Za-z0-9_]|$)', 1, 1, 'e', 2), '')
        ), ','), ',') AS extracted_codes
    FROM (
        SELECT
            REGEXP_REPLACE(
            REGEXP_REPLACE(
            REGEXP_REPLACE(
            REGEXP_REPLACE(
            REGEXP_REPLACE(study_name,
                '([0-9]{5})\\s+[Oo][Rr]\\s+([0-9]{5})', '\\1,\\2'),
                '([0-9]{5})\\s*/\\s*([0-9]{5})', '\\1,\\2'),
                '([0-9]{5})\\s*\\+\\s*([0-9]{5})', '\\1,\\2'),
                '([0-9]{5})\\s*-\\s*([0-9]{5})', '\\1,\\2'),
                '([0-9]{5})\\s*&\\s*([0-9]{5})', '\\1,\\2') AS study_name
        FROM (SELECT DISTINCT study_name FROM BRONZE.RGD_GOLD_AD.RADIOLOGY WHERE study_name IS NOT NULL) src
    ) normalized
),
code_lookup AS (
    SELECT
        b.study_name,
        b.extracted_codes,
        NULLIF(SPLIT_PART(b.extracted_codes, ',', 1), '') AS code_1,
        NULLIF(SPLIT_PART(b.extracted_codes, ',', 2), '') AS code_2,
        NULLIF(SPLIT_PART(b.extracted_codes, ',', 3), '') AS code_3,
        NULLIF(SPLIT_PART(b.extracted_codes, ',', 4), '') AS code_4
    FROM base b
),
cpt_std AS (
    SELECT
        c.study_name,
        NULLIF(c.extracted_codes, '') AS extracted_codes,
        NULLIF(TRIM(ARRAY_TO_STRING(ARRAY_CONSTRUCT_COMPACT(
            cpt1.PROCEDURECODE, hcpcs1.HCPC,
            cpt2.PROCEDURECODE, hcpcs2.HCPC,
            cpt3.PROCEDURECODE, hcpcs3.HCPC,
            cpt4.PROCEDURECODE, hcpcs4.HCPC
        ), ','), ','), '') AS proc_code_std
    FROM code_lookup c
    LEFT JOIN BRONZE.TNCPA.PROCEDURECODEREFERENCE cpt1 ON c.code_1 = cpt1.PROCEDURECODE AND REGEXP_INSTR(c.code_1, '^[0-9]{5}$') > 0
    LEFT JOIN UDM.SEMANTICS.HCPCS hcpcs1 ON c.code_1 = hcpcs1.HCPC AND REGEXP_INSTR(c.code_1, '^[A-Za-z][0-9]{4}$') > 0
    LEFT JOIN BRONZE.TNCPA.PROCEDURECODEREFERENCE cpt2 ON c.code_2 = cpt2.PROCEDURECODE AND REGEXP_INSTR(c.code_2, '^[0-9]{5}$') > 0
    LEFT JOIN UDM.SEMANTICS.HCPCS hcpcs2 ON c.code_2 = hcpcs2.HCPC AND REGEXP_INSTR(c.code_2, '^[A-Za-z][0-9]{4}$') > 0
    LEFT JOIN BRONZE.TNCPA.PROCEDURECODEREFERENCE cpt3 ON c.code_3 = cpt3.PROCEDURECODE AND REGEXP_INSTR(c.code_3, '^[0-9]{5}$') > 0
    LEFT JOIN UDM.SEMANTICS.HCPCS hcpcs3 ON c.code_3 = hcpcs3.HCPC AND REGEXP_INSTR(c.code_3, '^[A-Za-z][0-9]{4}$') > 0
    LEFT JOIN BRONZE.TNCPA.PROCEDURECODEREFERENCE cpt4 ON c.code_4 = cpt4.PROCEDURECODE AND REGEXP_INSTR(c.code_4, '^[0-9]{5}$') > 0
    LEFT JOIN UDM.SEMANTICS.HCPCS hcpcs4 ON c.code_4 = hcpcs4.HCPC AND REGEXP_INSTR(c.code_4, '^[A-Za-z][0-9]{4}$') > 0
),
study_std AS (
SELECT DISTINCT
    c.study_name,
    c.extracted_codes,
    c.proc_code_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), '^[0-9]{5,7}\\.[0-9]{3}[A-Z]{2,}$') > 0 THEN 'Non-Diagnostic / Administrative Entry'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '^IDSSEND[0-9.]+[A-Z]*$|^RAM[0-9]+$|^VARPROC$') > 0 THEN 'Non-Diagnostic / Administrative Entry'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '^(UNKNOWN|TEST|LETTER|SCREENING|DEFAULT RADIOLOGY|DIAGNOSTIC STUDY RESULT|RADIOLOGY PROCEDURE|RADIOLOGY REPORT|IMAGING INTERPRETATION|SUPPLEMENTAL REPORT|UNLISTED IMAGING ORDER|BASELINE|SPECIMEN EXAM SURGICAL|UC PROVIDER RECORD DC INSTR|VIR CONSULTATION|VIR PROGRESS NOTES|GFR LABS|DOCTOR 60 MINUTES)$') > 0 THEN 'Non-Diagnostic / Administrative Entry'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MED\\s+DECISION([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ESTAB\\s+PT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NEW\\s+PT([^A-Za-z0-9_]|$)') > 0 THEN 'Non-Diagnostic / Administrative Entry'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CONS\\s+SEDATION([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CONS\\s+SEDA([^A-Za-z0-9_]|$)') > 0 THEN 'Non-Diagnostic / Administrative Entry'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HOLTER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CARDIAC\\s+(EVENT|MOBILE)\\s+(TELEMETRY\\s+)?MONITOR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LOOP\\s+RECORDER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ICD\\s+MONITORING([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LONG-TERM\\s+CONTINUOUS\\s+MONITOR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MOBILE\\s+CARDIAC\\s+TELEMETRY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TELEMETRY/EVENT\\s+MONITOR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EVENT\\s+MONITOR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PACEMAKER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TILT\\s+TABLE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])STRESSTEST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])REMOTE\\s+BLOOD\\s+PRESSURE\\s+MONITORING([^A-Za-z0-9_]|$)') > 0 THEN 'Cardiac Monitoring'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CARDIOLITE([^A-Za-z0-9_]|$)') > 0 THEN 'Nuclear Medicine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])POLYSOMNOGRA(M|PHY)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SLEEP\\s+STUDY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PAP\\s+TITRATION([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MULTIPLE\\s+SLEEP\\s+LATENCY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UNATTENDED\\s+SLEEP([^A-Za-z0-9_]|$)') > 0 THEN 'Polysomnography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])NERVE\\s+CONDUCTION([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROMYOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EMG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROPHYSIOLOGY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])AUTONOMIC\\s+FUNCTION([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VISUAL\\s+FIELD\\s+TEST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VIDEONYSTAGMOGRAPH([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TYMPANOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])OPTICAL\\s+COHERENCE\\s+TOMOGRAM([^A-Za-z0-9_]|$)') > 0 THEN 'Electrodiagnostic Study'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PET/CT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PET CT([^A-Za-z0-9_]|$)') > 0 THEN 'Positron Emission Tomography (PET) / Computed Tomography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])XR/RF([^A-Za-z0-9_]|$)') > 0 THEN 'Digital Radiography / Radio Fluoroscopy'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])US DOPPLER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])US DUPLEX([^A-Za-z0-9_]|$)') > 0 THEN 'Ultrasound / Duplex Doppler'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])US ECHOCARDIOGRAM([^A-Za-z0-9_]|$)') > 0 THEN 'Ultrasound / Echocardiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])XA US([^A-Za-z0-9_]|$)') > 0 THEN 'X-Ray Angiography / Ultrasound'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CAT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LDCT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CTA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CTV([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CTAC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CTC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CTP([^A-Za-z0-9_]|$)') > 0 THEN 'Computed Tomography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PET([^A-Za-z0-9_]|$)') > 0 THEN 'Positron Emission Tomography (PET)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PT([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PT/|/PT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PT\\s+(PANEL|COAGULATION)|(^|[^A-Za-z0-9_])PROTIME([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])INR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PTT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ESTAB\\s+PT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NEW\\s+PT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MED\\s+DECISION([^A-Za-z0-9_]|$)') > 0) THEN 'Positron Emission Tomography (PET)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MRA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ZZMRA([^A-Za-z0-9_]|$)') > 0 THEN 'Magnetic Resonance Angiography (MA - Retired) / Magnetic Resonance'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MRI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MRV([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MRCP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])3TMRI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TMRI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])3TMRA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MR([^A-Za-z0-9_]|$)') > 0 THEN 'Magnetic Resonance'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])DEXA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DXA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DEXASCAN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BONE\\s+MINERAL\\s+DENSITY([^A-Za-z0-9_]|$)') > 0 THEN 'Bone Densitometry (X-Ray)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MAMM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MAMMO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MMAMMO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MAMMOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MAMMOGRAPHY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FFD([^A-Za-z0-9_]|$)') > 0 THEN 'Mammography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MG([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MYASTHENIA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])GRAVIS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EVALUATION([^A-Za-z0-9_]|$)') > 0) THEN 'Mammography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])US([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ULTRASOUND([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])USV([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BI US([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])OB US([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SONOGRAPHY([^A-Za-z0-9_]|$)') > 0 THEN 'Ultrasound'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])XA([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ANTI-XA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANTI XA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HEPARIN([^A-Za-z0-9_]|$)') > 0) THEN 'X-Ray Angiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ANG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANGIO([^A-Za-z0-9_]|$)') > 0 THEN 'X-Ray Angiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CR([^A-Za-z0-9_]|$)') > 0 THEN 'Computed Radiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])DX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])XR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])X-RAY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])XRAY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])XRY([^A-Za-z0-9_]|$)') > 0 THEN 'Digital Radiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])DR([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HLA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TYPING([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DQ([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DP([^A-Za-z0-9_]|$)') > 0) THEN 'Digital Radiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RF([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RHEUMATOID([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FACTOR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANTI-CCP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SERUM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TITER([^A-Za-z0-9_]|$)') > 0) THEN 'Radio Fluoroscopy'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ECG[0-9]*([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EKG[0-9]*([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROCARDIOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROCARDIOGRAPH([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PED\\s+ECG([^A-Za-z0-9_]|$)') > 0 THEN 'Electrocardiography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])EEG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROCEPHANLOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELECTROENCEPHALOGRAM([^A-Za-z0-9_]|$)') > 0 THEN 'Electroencephalography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BARIUM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ESOPHAGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ESOPH\\s*\\(BA\\s*SWAL\\)[A-Za-z0-9_]|(^|[^A-Za-z0-9_])SWALLOW(ING)?\\s+(FUNCTION|STUDY)?([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SWALL\\s*FUNC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VFSS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ERCP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CYSTOGRA(M|PHY)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NEPHROSTOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EPIDUROGRAPHY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MYELOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UROGRAPHY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SHUNT SERIES([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DILATION OF URETERS([^A-Za-z0-9_]|$)') > 0 THEN 'Radio Fluoroscopy'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FLUORO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FLU([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FLUOROSCOPY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FLUOROSCOPIC([^A-Za-z0-9_]|$)') > 0 THEN 'Radio Fluoroscopy'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ECHO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ECHOCARDIOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ECHOCARDIOGRAPHY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TEE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TTE([^A-Za-z0-9_]|$)') > 0 THEN 'Echocardiography (EC - Retired) / Ultrasound'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FS([^A-Za-z0-9_]|$)') > 0 THEN 'Fundoscopy (FS - Retired) / Ophthalmic Photography'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])NM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BONE\\s+SCAN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PHOSPHORUS\\s+THERAPY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RADIOPH(ARMACEUTICAL)?\\s+LOC([^A-Za-z0-9_]|$)') > 0 THEN 'Nuclear Medicine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ENDOSCOPY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EGD([^A-Za-z0-9_]|$)') > 0 THEN 'Endoscopy'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CD([^A-Za-z0-9_]|$)') > 0 THEN 'Color Flow Doppler (CD - Retired) / Ultrasound'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TCD([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DUPLEX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])DOPPLER([^A-Za-z0-9_]|$)') > 0 THEN 'Duplex Doppler (DD - Retired) / Ultrasound'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])AUDIO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])AUDIOMETRY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])AUDITORY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HEARING([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])AUDIOGRAM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ACOUSTIC([^A-Za-z0-9_]|$)') > 0 THEN 'Audio'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RP([^A-Za-z0-9_]|$)') > 0 THEN 'Radiotherapy Plan'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RT([^A-Za-z0-9_]|$)') > 0 AND NOT (REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CREATININE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CREAT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RENAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])KIDNEY([^A-Za-z0-9_]|$)') > 0) THEN 'Radiographic Imaging (RG) / Interventional Radiology'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RAD([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])IR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])INTERVENTIONAL RADIOLOGY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PICC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MIDLINE CATHETER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PORT REMOVAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])IVC FILTER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])INVASIVE VASCULAR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RFA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VENASEAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])IVUS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PHLEB([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])STENT CONSULT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORACENTES([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BLOOD PATCH([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EPIDURAL STEROID([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANES NERVE BLOCK([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PARAVERT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EPIDRL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NEURLYTC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SPECIAL PROCEDURE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LUMBAR PUNCTURE([^A-Za-z0-9_]|$)') > 0 THEN 'Radiographic Imaging (RG) / Interventional Radiology'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SPECT([^A-Za-z0-9_]|$)') > 0 THEN 'Single-Photon Emission Computed Tomography (ST - Retired) / Nuclear Medicine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BIOPSY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])OHS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])I-123([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])1-131([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MPI([^A-Za-z0-9_]|$)') > 0 THEN 'Other'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\s*(-\\s*[0-9]+)?\\+?\\s*VIEWS?([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MINIMUM\\s+[0-9]+\\s+VIEWS?([^A-Za-z0-9_]|$)') > 0 THEN 'Digital Radiography'
        ELSE NULL
    END AS modality_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\.?[0-9]*\\s*T([^A-Za-z0-9_]|$)') > 0 AND REGEXP_INSTR(UPPER(c.study_name), 'W[/[:space:]]?WO|W\\s?&\\s?W/?O|W\\s?AND\\s?W/?O|WITHOUT/WITH|WITH/WITHOUT|WWO|WO/W|(^|[^A-Za-z0-9_])WO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W/O([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WITHOUT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NO CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO C([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WITH CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W C([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W/[A-Za-z0-9_]|(^|[^A-Za-z0-9_])CON([^A-Za-z0-9_]|$)') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '([0-9]+\\.?[0-9]*)\\s*[Tt]([^A-Za-z0-9_]|$)', 1, 1, 'e', 1), 'T')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+-[0-9]+\\s*V([^A-Za-z0-9_]|$)') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '([0-9]+-[0-9]+)\\s*[Vv]([^A-Za-z0-9_]|$)', 1, 1, 'e', 1), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\s*V([^A-Za-z0-9_]|$)') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '([0-9]+)\\s*[Vv]([^A-Za-z0-9_]|$)', 1, 1, 'e', 1), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+-[0-9]+\\s*VIEW.*(\\+|AND).*[0-9]+-[0-9]+\\s*VIEW|[0-9]+\\s*VIEWS?.*\\+.*[0-9]+\\s*VIEW') > 0
            THEN CONCAT(REGEXP_REPLACE(REGEXP_SUBSTR(c.study_name, '[0-9]+-[0-9]+|[0-9]+\\s*VIEWS?'), '\\s*VIEWS?$', ''), ' Views + ', REGEXP_SUBSTR(c.study_name, '([0-9]+)\\s*VIEW', 1, 2, 'e', 1), ' View')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[><=]{1,2}\\s*[0-9]+\\s*VIEWS?') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[><=]{1,2}'), REGEXP_SUBSTR(c.study_name, '[0-9]+'), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+-[0-9]+\\s*VIEW') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[0-9]+-[0-9]+'), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(MIN|MINIMUM)(\\s+OF)?\\s*(ONE|TWO|THREE|FOUR|FIVE|SIX|[0-9]+)\\s*(V([^A-Za-z0-9_]|$)|VWS|VIEW|VIEWS)') > 0
            THEN CONCAT('Min ', COALESCE(REGEXP_SUBSTR(c.study_name, '([0-9]+)\\s*(V([^A-Za-z0-9_]|$)|VWS|VIEW|VIEWS)', 1, 1, 'e', 1),
                CASE
                    WHEN REGEXP_INSTR(UPPER(c.study_name), 'ONE\\s*(V|VIEW|VIEWS)') > 0 THEN '1'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), 'TWO\\s*(V|VIEW|VIEWS)') > 0 THEN '2'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), 'THREE\\s*(V|VIEW|VIEWS)') > 0 THEN '3'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), 'FOUR\\s*(V|VIEW|VIEWS)') > 0 THEN '4'
                END), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\s*[\\+]\\s*VIEWS?|[0-9]+\\s*PLUS\\s*VIEWS?') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[0-9]+'), '+ Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\s*OR\\s*MORE\\s*VIEWS?') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[0-9]+'), ' or More Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\s*OR\\s*[0-9]+\\s*VIEWS?') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[0-9]+'), ' or ', REGEXP_SUBSTR(c.study_name, '[0-9]+', 1, 2), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])(ONE|TWO|THREE|FOUR|FIVE|SIX)\\s*VIEWS?([^A-Za-z0-9_]|$)') > 0
            THEN CONCAT(
                CASE
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ONE\\s*VIEWS?') > 0 THEN '1'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TWO\\s*VIEWS?') > 0 THEN '2'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])THREE\\s*VIEWS?') > 0 THEN '3'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FOUR\\s*VIEWS?') > 0 THEN '4'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FIVE\\s*VIEWS?') > 0 THEN '5'
                    WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SIX\\s*VIEWS?') > 0 THEN '6'
                END, ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(LESS\\s*THAN|<)\\s*[0-9]+\\s*(V([^A-Za-z0-9_]|$)|VIEW|VIEWS)') > 0
            THEN CONCAT('Less Than ', REGEXP_SUBSTR(c.study_name, '([0-9]+)\\s*(V([^A-Za-z0-9_]|$)|VWS|VIEW|VIEWS)', 1, 1, 'e', 1), ' Views')
        WHEN REGEXP_INSTR(UPPER(c.study_name), '[0-9]+\\+?\\s*VIEWS?') > 0
            THEN CONCAT(REGEXP_SUBSTR(c.study_name, '[0-9]+'), ' Views')
        ELSE NULL
    END AS strength_views_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'W[/[:space:]]?WO|W\\s?&\\s?W/?O|W\\s?AND\\s?W/?O|W\\s?OR\\s?W/?O|WITH\\s?AND\\s?W/?O|WO\\+W|W\\+W/?O|WITHOUT/WITH|WITH/WITHOUT|W\\s?AND\\s?WOW|WO,\\s?W|W,\\s?WO|WWO|W/W/O|WO/W|W/&W/O|W AND OR WO|W WO|W\\s?W/?O|WO\\s?W') > 0 THEN 'With and Without Contrast'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])WO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W/O([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WITHOUT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W/O CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NO CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO C([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO CONTRAST([^A-Za-z0-9_]|$)') > 0 THEN 'Without Contrast'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])W CON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WITH CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W C([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W/[A-Za-z0-9_]|(^|[^A-Za-z0-9_])CON([^A-Za-z0-9_]|$)') > 0 THEN 'With Contrast'
        ELSE NULL
    END AS contrast_type_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CHEST.*(ABDOMEN|ABD).*(PELVIS|PELV)|CHEST/ABD/PELVIS|CHEST ABDOMEN PELVIS|CHEST\\+ABD.*PELVIS') > 0 THEN 'Chest, Abdomen, Pelvis'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CHEST.*(ABDOMEN|ABD)|CHEST\\+ABD') > 0 THEN 'Chest, Abdomen'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CHEST.*THORAX|CHEST/THORAX') > 0 THEN 'Chest, Thorax'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(ABDOMEN|ABD).*(PELVIS|PELV)|(PELVIS|PELV).*(ABDOMEN|ABD)') > 0 THEN 'Abdomen, Pelvis'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'HEAD.*NECK|NECK.*HEAD|NECK/HEAD') > 0 THEN 'Head, Neck'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'ORB.*FAC.*NCK|ORBIT.*FACE.*NECK|ORBIT/FACE/NK') > 0 THEN 'Orbit, Face, Neck'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'ORBIT.*SELLA|ORBIT\\+SELLA|ORBIT SELLA POSS|ORBIT\\+SELLA\\+PF') > 0 THEN 'Orbit, Sella'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CERVICOTHORACOLUMBAR|CERVICO.*THORACO.*LUMBAR') > 0 THEN 'Thoracic Spine, Lumbar Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'THORACO.?LUMBAR|THORACOLUMBAR|THOR.*LUM[B]|THOR\\+LU[MB]') > 0 THEN 'Thoracic Spine, Lumbar Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'LUMBOSACRAL PLEXUS') > 0 THEN 'Lumbar Spine, Sacrum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'LUMBO.?SACRAL|LUMB.?SACR|LUMBO SACRAL|LUMBOSACRAL') > 0 THEN 'Lumbar Spine, Sacrum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'SACRUM.*(AND|\\+|/).?COCCYX|SACRUM COCCYX|SACRUM/COCCYX') > 0 THEN 'Sacrum, Coccyx'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FACIAL.*SINUS|SINUS.*FACIAL|FACIAL/SINUS|MAX.*FAC.*SIN|MAXILLOFACIAL|MAXIOFACIAL|MAXFACIAL|MAXILLA|SINUS FACIAL|MAX/FAC/SIN|MAXFACIAL BONES') > 0 THEN 'Facial Bones, Sinuses'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'TIB.?FIB|TIBIA.?FIBUL|TIBIA AND FIBULA|TIBIA/FIBULA|TIB & FIB|TIB\\+FIBULA|TIBIA\\+FIBULA|TM JOINTS|TIB\\s*\\\\T\\\\\\s*FIB|TIB\\s+T\\s+FIB') > 0 THEN 'Tibia, Fibula'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FOREARM.*RADIUS|FOREARM.*ULNA|RADIUS.*ULNA|FOREARM/RADIUS') > 0 THEN 'Forearm, Radius, Ulna'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CAROTID.*NECK|CAROTID/NECK|VASC CAROTID|CAROTIDS') > 0 THEN 'Carotid, Neck'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'THYROID.*NECK|THY.*NECK|THYROID/NECK') > 0 THEN 'Thyroid, Neck'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'LIVER.*GALLBLADDER.*PANCREAS|LIVER GALLBLADDER PANCREAS') > 0 THEN 'Liver, Gallbladder, Pancreas'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'ILIUM.*STERNUM.*RIB|ILIUM STERNUM RIB') > 0 THEN 'Ilium, Sternum, Rib'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'A-?C JOINTS|ACROMIOCLAVICULAR JOINTS|STERNOCLAVIC|STERNOCLAVICULAR') > 0 THEN 'Acromioclavicular Joints'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TMJ([^A-Za-z0-9_]|$)|TEMPOROMANDIBULAR|TEMPOROMANDIBULAR JOINT|TMJ BILATERAL') > 0 THEN 'Temporomandibular Joint'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'VASC EXT LOWR|VASC EXTREMITY LOWER|LOWER EXTREMITY VENOUS|LOWER EXT VENOUS|LOWER EXTREMITY ARTERIES|LOWER EXT ARTERIAL|ARTERIAL LOW.*EXT|ARTERIAL LOWER EXT|ARTERIAL LOWER EXTREMITY|LOWER EXTREMITY ARTERI') > 0 THEN 'Lower Extremity (Vascular)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'UPPER EXTREMITY VENOUS|UPPER EXT.*ARTERIAL|ARTERIAL UPPER EXT|ARTERIAL UPPER EXTREMITY|UPPER EXTREMITY ARTERIAL|LT UPPER VENOUS|UPPER OR LOWER EXT ARTERIAL') > 0 THEN 'Upper Extremity (Vascular)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'VASC TRANSCRANIAL|TRANS CRANIAL|TRANSCRANIAL|VASC JUGULAR|JUGULAR.*SUBCLAVIAN') > 0 THEN 'Transcranial (Vascular)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CEREBRAL ARTERIES|EXTRACRANIAL ARTERIES') > 0 THEN 'Cerebral Arteries'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LOWER EXTREMIT|(^|[^A-Za-z0-9_])LOWER EXT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LOWER EXTR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LWR EXT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LOW EXT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LEFT LOWER EXTREMITY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RIGHT LOWER EXTREMITY([^A-Za-z0-9_]|$)|LOWER EXT.*NOT.*JNT|LOWER EXT.*NON|LWR EXT NOT JT|LOWER LEG|LOWER BACK|EXTREMITY LOWER|EXTREMITY.*LOWER') > 0 THEN 'Lower Extremity'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])UPPER EXTREMIT|(^|[^A-Za-z0-9_])UPPER EXT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UPR.*EXT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UPR/LXTR([^A-Za-z0-9_]|$)|UP EXT JT|LEFT EXTREMITY.*UPPER|UPPER EXT.*JOINT|UPPER EXT NON JOINT|UPPER EXTREMITY.*MUSCULO|EXTREMITY UPPER|EXTREMITY.*UPPER|LEFT EXTREMITY JOINT UPPER|RIGHT EXTREMITY JOINT LOWER') > 0 THEN 'Upper Extremity'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'BRACHIAL PLEXUS|RIGHT BRACHIAL PLEXUS|(^|[^A-Za-z0-9_])BRACHPLEX([^A-Za-z0-9_]|$)') > 0 THEN 'Brachial Plexus'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'SPINAL CANAL|SPINAL CORD|THORACIC SPINAL CORD|SPINAL CORD DORSAL') > 0 THEN 'Spinal Canal'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'SACROILIAC|SACROILIAC JOINT|SACROILIAC JNTS|S-?I-?\\s*JOINTS?') > 0 THEN 'Sacroiliac Joint'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])KUB([^A-Za-z0-9_]|$)') > 0 THEN 'Kidney, Ureter, Bladder'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BLADDER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CYSTOGRA(M|PHY)([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CYSTOGRAM([^A-Za-z0-9_]|$)') > 0 THEN 'Bladder'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ABDOMEN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ABD([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ABDOMINAL([^A-Za-z0-9_]|$)') > 0 THEN 'Abdomen'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ANKLE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ANK([^A-Za-z0-9_]|$)') > 0 THEN 'Ankle'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])AORTA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORACIC AORTA([^A-Za-z0-9_]|$)') > 0 THEN 'Aorta'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ARTERY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ARTERIAL([^A-Za-z0-9_]|$)') > 0 THEN 'Arterial'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'AUDITORY CANAL') > 0 THEN 'Auditory Canal'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'AXIAL SKELETON') > 0 THEN 'Axial Skeleton'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BONE([^A-Za-z0-9_]|$)') > 0 THEN 'Bone'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BRAIN\\s*STEM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BRN\\s*STEM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BRAINSTEM([^A-Za-z0-9_]|$)') > 0 THEN 'Brain Stem'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BRAIN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BRIAN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BRIN([^A-Za-z0-9_]|$)') > 0 THEN 'Brain'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])IAC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])IACS([^A-Za-z0-9_]|$)|INTERNAL AUDITORY|AUDITORY MEATUS|AUDITORY CANAL MRI') > 0 THEN 'Internal Auditory Canal'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TRIGEMINAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])5TH.*NERVE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CN\\s*V([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CRANIAL NERVE\\s*5([^A-Za-z0-9_]|$)') > 0 THEN 'Trigeminal Nerve'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])7TH.*NERVE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CN\\s*VII([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CRANIAL NERVE\\s*7([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FACIAL NERVE([^A-Za-z0-9_]|$)') > 0 THEN 'Facial Nerve'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])8TH.*NERVE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CN\\s*VIII([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CRANIAL NERVE\\s*8([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ACOUSTIC NEUROMA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VESTIBULOCOCHLEAR([^A-Za-z0-9_]|$)') > 0 THEN 'Acoustic Nerve'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CARDIAC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CARDIOVASC([^A-Za-z0-9_]|$)') > 0 THEN 'Heart'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SACRAL PLEXUS([^A-Za-z0-9_]|$)') > 0 THEN 'Sacrum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'MUSCLE.*(^|[^A-Za-z0-9_])UE([^A-Za-z0-9_]|$)|MUSCLE.*UPPER|MUSCLE.*(^|[^A-Za-z0-9_])UPR([^A-Za-z0-9_]|$)') > 0 THEN 'Upper Extremity'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'MUSCLE.*(^|[^A-Za-z0-9_])LE([^A-Za-z0-9_]|$)|MUSCLE.*LOWER|MUSCLE.*(^|[^A-Za-z0-9_])LWR([^A-Za-z0-9_]|$)') > 0 THEN 'Lower Extremity'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'VISUAL EVOKED|EVOKED.*VISUAL|EVOKED.*POTENTIAL.*VIS') > 0 THEN 'Eye / Orbit'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])L-SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])L SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LS-SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])L-S SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LS SPINE([^A-Za-z0-9_]|$)') > 0 THEN 'Lumbar Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])T-SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])T SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORACIC SPINE([^A-Za-z0-9_]|$)') > 0 THEN 'Thoracic Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BREAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BREASTS([^A-Za-z0-9_]|$)') > 0 THEN 'Breast'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CALF([^A-Za-z0-9_]|$)') > 0 THEN 'Calf'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CAROTID([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CAROTIDS([^A-Za-z0-9_]|$)') > 0 THEN 'Carotid'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CERVICAL SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SPINE CERVICAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C-SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C[- ]?SP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CSP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C-SPINEL([^A-Za-z0-9_]|$)') > 0 THEN 'Cervical Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CERVICAL([^A-Za-z0-9_]|$)') > 0 THEN 'Cervical'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CHEST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PA CHEST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CHEST PA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORAX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RIBS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PNEUMOTHORAX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORACENTESIS([^A-Za-z0-9_]|$)') > 0 THEN 'Chest'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])CLAVICLE([^A-Za-z0-9_]|$)') > 0 THEN 'Clavicle'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])COCCYX([^A-Za-z0-9_]|$)') > 0 THEN 'Coccyx'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])COLON([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LARGE INTESTINE([^A-Za-z0-9_]|$)') > 0 THEN 'Colon'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'CRANIAL NERVE') > 0 THEN 'Cranial Nerve'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])EAR([^A-Za-z0-9_]|$)') > 0 THEN 'Ear'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ELBOW([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ELB([^A-Za-z0-9_]|$)') > 0 THEN 'Elbow'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])ESOPHAGUS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TRANSESOPHAGEAL([^A-Za-z0-9_]|$)') > 0 THEN 'Esophagus'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])EXTRACRANIAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EXTRACRAN([^A-Za-z0-9_]|$)') > 0 THEN 'Extracranial'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])EYE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ORBIT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ORBITS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ORB([^A-Za-z0-9_]|$)|OPTIC NERVE') > 0 THEN 'Eye / Orbit'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FACE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FACIAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FACIAL BONES([^A-Za-z0-9_]|$)') > 0 THEN 'Face'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FEMUR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FEM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LATERAL FEMORAL([^A-Za-z0-9_]|$)') > 0 THEN 'Femur'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FINGERS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FINGER([^A-Za-z0-9_]|$)') > 0 THEN 'Fingers'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FOOT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FEET([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HEEL([^A-Za-z0-9_]|$)') > 0 THEN 'Foot'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FOREARM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FORE([^A-Za-z0-9_]|$)') > 0 THEN 'Forearm'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])GALLBLADDER([^A-Za-z0-9_]|$)') > 0 THEN 'Gallbladder'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])GI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UGI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])GASTRIC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])GASTROINTESTINAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SMALL INTESTINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])STOMACH([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BOWEL([^A-Za-z0-9_]|$)') > 0 THEN 'Gastric / GI'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'GREATER OCCIPITAL|OCCIPITAL') > 0 THEN 'Occipital'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])GROIN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ILIOINGUINAL([^A-Za-z0-9_]|$)') > 0 THEN 'Groin'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HAND([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HANDS([^A-Za-z0-9_]|$)') > 0 THEN 'Hand'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HEAD([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ORBITS([^A-Za-z0-9_]|$)') > 0 THEN 'Head'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HEART([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TRANSTHORACIC([^A-Za-z0-9_]|$)') > 0 THEN 'Heart'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HIP([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HIPS([^A-Za-z0-9_]|$)') > 0 THEN 'Hip'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])HUMERUS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HUM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])UPPER ARM([^A-Za-z0-9_]|$)') > 0 THEN 'Humerus / Upper Arm'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])INTRACRANIAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])INTRACRAN([^A-Za-z0-9_]|$)') > 0 THEN 'Intracranial'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])KIDNEY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])KIDNEYS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RENAL([^A-Za-z0-9_]|$)') > 0 THEN 'Kidney'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])KNEE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])KNEES([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])KN([^A-Za-z0-9_]|$)') > 0 THEN 'Knee'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LEG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LOWER LEG([^A-Za-z0-9_]|$)') > 0 THEN 'Leg'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LIVER([^A-Za-z0-9_]|$)') > 0 THEN 'Liver'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'LUMBAR PLEXUS|LUMPLEX') > 0 THEN 'Lumbar Plexus'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LUMBAR SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SPINE LUMBAR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LUMBOSACRAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LUMOSACRAL([^A-Za-z0-9_]|$)') > 0 THEN 'Lumbar Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LUMBAR([^A-Za-z0-9_]|$)') > 0 THEN 'Lumbar'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LUNG([^A-Za-z0-9_]|$)') > 0 THEN 'Lung'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'LYMPH NODE') > 0 THEN 'Lymph Node'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MANDIBLE([^A-Za-z0-9_]|$)') > 0 THEN 'Mandible'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])MASTOIDS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MASTOID([^A-Za-z0-9_]|$)') > 0 THEN 'Mastoids'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])NECK([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NECK SOFT TISSUE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THROAT([^A-Za-z0-9_]|$)') > 0 THEN 'Neck'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PANCREAS([^A-Za-z0-9_]|$)') > 0 THEN 'Pancreas'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PARATHYROID([^A-Za-z0-9_]|$)') > 0 THEN 'Parathyroid'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PELVIS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PELVIC([^A-Za-z0-9_]|$)') > 0 THEN 'Pelvis'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PITUITARY([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PITUITARY GLAND([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SELLA TURCICA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SELLA([^A-Za-z0-9_]|$)') > 0 THEN 'Pituitary'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PROSTATE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RECTAL([^A-Za-z0-9_]|$)') > 0 THEN 'Prostate / Rectal'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RETROPERITONEUM([^A-Za-z0-9_]|$)') > 0 THEN 'Retroperitoneum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SACRUM([^A-Za-z0-9_]|$)') > 0 THEN 'Sacrum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SCAPULA([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SCAP([^A-Za-z0-9_]|$)') > 0 THEN 'Scapula'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SCOLIOSIS([^A-Za-z0-9_]|$)') > 0 THEN 'Scoliosis'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SCROTAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SCROTUM([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TESTICULAR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TESTICLE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TESTES([^A-Za-z0-9_]|$)') > 0 THEN 'Scrotal / Testicular'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SHOULDER([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SH([^A-Za-z0-9_]|$)|UPPER EXT JOINT SHOULDER|(^|[^A-Za-z0-9_])SHOULDERS([^A-Za-z0-9_]|$)') > 0 THEN 'Shoulder'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SINUS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SINUSES([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NASAL([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SINUS/NASAL([^A-Za-z0-9_]|$)') > 0 THEN 'Sinuses'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SKULL([^A-Za-z0-9_]|$)') > 0 THEN 'Skull'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'SPINAL CORD DORSAL') > 0 THEN 'Spinal Cord'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SPINE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])SCPINE([^A-Za-z0-9_]|$)') > 0 THEN 'Spine'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])SPLEEN([^A-Za-z0-9_]|$)') > 0 THEN 'Spleen'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])STERNUM([^A-Za-z0-9_]|$)') > 0 THEN 'Sternum'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TEETH([^A-Za-z0-9_]|$)') > 0 THEN 'Teeth'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])THUMB([^A-Za-z0-9_]|$)') > 0 THEN 'Thumb'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'TEMPORAL BONE') > 0 THEN 'Temporal Bone'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])THIGH([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THIGHS([^A-Za-z0-9_]|$)') > 0 THEN 'Thigh'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])THORACIC([^A-Za-z0-9_]|$)') > 0 THEN 'Thoracic'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])THYROID([^A-Za-z0-9_]|$)') > 0 THEN 'Thyroid'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TOES([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TOE([^A-Za-z0-9_]|$)') > 0 THEN 'Toes'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])TORSO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PE TORSO([^A-Za-z0-9_]|$)') > 0 THEN 'Torso'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'TRANSVAGINAL|TRANS-VAGINAL|TRANS VAGINAL') > 0 THEN 'Transvaginal'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])UTERUS([^A-Za-z0-9_]|$)') > 0 THEN 'Uterus'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'VAGUS NERVE') > 0 THEN 'Vagus Nerve'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])VEINS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])VENOUS([^A-Za-z0-9_]|$)') > 0 THEN 'Veins'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'WHOLE BODY') > 0 THEN 'Whole Body'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])WRIST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WRISTS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WR([^A-Za-z0-9_]|$)') > 0 THEN 'Wrist'
        ELSE NULL
    END AS body_part_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])BILATERAL([^A-Za-z0-9_]|$)') > 0 THEN 'Bilateral'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])UNILATERAL([^A-Za-z0-9_]|$)') > 0 THEN 'Unilateral'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])LEFT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LT([^A-Za-z0-9_]|$)') > 0 THEN 'Left'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])RIGHT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])RT([^A-Za-z0-9_]|$)') > 0 THEN 'Right'
        ELSE NULL
    END AS laterality_std,
    CASE
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLORBETAPIR|AMYVID|A9591|F-?18\\s*FLORBETAPIR|18F-?FLORBETAPIR|\\[18F\\]\\s*FLORBETAPIR') > 0 THEN 'Florbetapir F18 (Amyvid)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLUTEMETAMOL|VIZAMYL|A9592|F-?18\\s*FLUTEMETAMOL|18F-?FLUTEMETAMOL|\\[18F\\]\\s*FLUTEMETAMOL') > 0 THEN 'Flutemetamol F18 (Vizamyl)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLORBETABEN|NEURACEQ|A9593|F-?18\\s*FLORBETABEN|18F-?FLORBETABEN|\\[18F\\]\\s*FLORBETABEN') > 0 THEN 'Florbetaben F18 (Neuraceq)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PIB([^A-Za-z0-9_]|$)|PITTSBURGH\\s*COMPOUND|F-?18\\s*PIB|18F-?PIB') > 0 THEN 'PiB F18 (Pittsburgh Compound-B)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'PIFLUFOLASTAT|PYLARIFY|A9816|DCFPYL') > 0 THEN 'Piflufolastat F18 (Pylarify)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLOTUFOLASTAT|POSLUMA|A9815|PSMA-?1007') > 0 THEN 'Flotufolastat F18 (Posluma)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])PSMA([^A-Za-z0-9_]|$)') > 0 AND REGEXP_INSTR(UPPER(c.study_name), 'F-?18|(^|[^A-Za-z0-9_])F18([^A-Za-z0-9_]|$)|\\[18F\\]|18F-?') > 0 THEN 'F18 - PSMA Tracer (Unspecified)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FDG([^A-Za-z0-9_]|$)|FLUORODEOXYGLUCOSE|FLUDEOXYGLUCOSE|A9552|FDG-?PET') > 0 THEN 'FDG F18 (Fluorodeoxyglucose)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'SODIUM\\s*FLUORIDE|(^|[^A-Za-z0-9_])NAF([^A-Za-z0-9_]|$)|A9580|F-?18\\s*FLUORIDE|18F-?FLUORIDE|18F-?NAF') > 0 THEN 'Sodium Fluoride F18 (NaF)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])FDOPA([^A-Za-z0-9_]|$)|FLUORODOPA|FLUORO-?DOPA|A9600|F-?18\\s*FDOPA|18F-?FDOPA|18F-?DOPA') > 0 THEN 'Fluorodopa F18 (FDOPA)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLUCICLOVINE|AXUMIN|A9584|(^|[^A-Za-z0-9_])FACBC([^A-Za-z0-9_]|$)') > 0 THEN 'Fluciclovine F18 (Axumin)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'FLORTAUCIPIR|TAUVID|A9814|TAU\\s*PET') > 0 THEN 'Flortaucipir F18 (Tauvid)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])F-?18([^A-Za-z0-9_]|$)|\\[18F\\]|18F-?|(^|[^A-Za-z0-9_])F18([^A-Za-z0-9_]|$)') > 0 THEN 'F18 - Tracer Not Specified'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'GA-?68\\s*DOTATATE|NETSPOT|(^|[^A-Za-z0-9_])DOTATATE([^A-Za-z0-9_]|$)') > 0 THEN 'Ga68-DOTATATE (Netspot)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'GA-?68\\s*DOTATOC|(^|[^A-Za-z0-9_])DOTATOC([^A-Za-z0-9_]|$)') > 0 THEN 'Ga68-DOTATOC'
        WHEN REGEXP_INSTR(UPPER(c.study_name), 'GA-?68\\s*PSMA|ILLUCCIX|LOCAMETZ|(^|[^A-Za-z0-9_])PSMA-?11([^A-Za-z0-9_]|$)') > 0 THEN 'Ga68-PSMA-11 (Illuccix/Locametz)'
        WHEN REGEXP_INSTR(UPPER(c.study_name), '(^|[^A-Za-z0-9_])GA-?68([^A-Za-z0-9_]|$)|\\[68GA\\]|68GA-?|(^|[^A-Za-z0-9_])GALLIUM\\s*68([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])GALLIUM-?68([^A-Za-z0-9_]|$)') > 0 THEN 'Ga68 - Tracer Not Specified'
        ELSE NULL
    END AS tracer_name_std
FROM cpt_std c
),
cpt_clean AS (
    SELECT DISTINCT PROCEDURECODE, COMMONDESCRIPTION, UPPER(COMMONDESCRIPTION) AS DESC_U
    FROM BRONZE.TNCPA.PROCEDURECODEREFERENCE
    WHERE (
           REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])MRI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MR([^A-Za-z0-9_]|$)|FMRI|QMRCP|MAGNETIC RESONANCE') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])CT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CAT SCAN([^A-Za-z0-9_]|$)|COMPUTED TOMOGRAPHY') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])PET([^A-Za-z0-9_]|$)|POSITRON') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])US([^A-Za-z0-9_]|$)|ULTRASOUND|ULTRASONOGRAPHY|SONOGRAM|SONOGRAPHY') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])ECHO([^A-Za-z0-9_]|$)|ECHOCARDIOGRAPHY|ECHOCARDIOGRAM') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'MAMMO|MAMMOGRAM|MAMMOGRAPHY') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])DXA([^A-Za-z0-9_]|$)|BONE DENSIT|BONE MINERAL') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])XR([^A-Za-z0-9_]|$)|X-?RAY|RADIOGRAPH|RADIOGRAM|RADIOLOGIC EXAM') > 0
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'FLUORO|FLUOROSCOP') > 0
        OR (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'ANGIOGRAPH|ARTERIOGRAM|VENOGRAM|(^|[^A-Za-z0-9_])ANGIO([^A-Za-z0-9_]|$)') > 0
            AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'ANGIOPLAST|ANGIOPLST|ANGIOSCOP|ATHERECT|STENT|REVSC|REVASC|BALO ANGIO|BALLO ANGIO|ANGIO-SEAL|ANGIO-JET|ANGIOSTOMY|CATH/ANGIO') > 0))
        OR REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])SPECT([^A-Za-z0-9_]|$)|SINGLE PHOTON') > 0
        OR (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'NUCLEAR MEDICINE|NUCLEAR MED|NUCLEAR IMAG|NUCLEAR EXAM|NUCLEAR LOCALIZ|NUCLEAR SCAN|NUCLEAR TX|NUCLEAR RX|NUCLEAR THERAPY|RADIONUCLIDE|SCINTIGRAPHY|SCINTIMAMMO|PLANAR IMAG|PLANAR W/|PLANAR SING|PLANAR MULT|GATED HEART PLANAR|TUMOR IMAGING|MYOCRD IMG') > 0
            AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'ANTINUCLEAR|NUCLEAR ANTI|MONONUCLEAR|NUCLEAR MATRIX|NUCLEAR CELL|EPSTEIN.*NUCLEAR|PLANAR BACK|PLANAR SEAT|NONHEMATO NUCLEAR') > 0))
    )
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'INJECTION[,[:space:]]|(^|[^A-Za-z0-9_])INJ[,[:space:]]|(^|[^A-Za-z0-9_])INJ\\.|(^|[^A-Za-z0-9_])INJ$|ORAL[,[:space:]]|INFUSION') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])MG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])ML([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])IU([^A-Za-z0-9_]|$)|MG/|MCG|(^|[^A-Za-z0-9_])UNIT([^A-Za-z0-9_]|$)') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'ANTIBOD|ANTIGEN|ASSAY|(^|[^A-Za-z0-9_])ANA([^A-Za-z0-9_]|$)|EPSTEIN|MATRIX PROTEIN|MONONUCLEAR') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'KNEE-SHIN|KNEE DISART|MYOELECTRON|BRACHYTX|SWITCH CT|GREIFER|ULTRA-LIGHT') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'PT DOC|NO DOC|DOC RSN|CLIN DOC|NOT PERF|CARE DOC|PT NOT DOC|PT INELIG|CLIN NOT|DOC PT|PT RECEIV|PT REAS|PT MBHT|MED REAS|MEDRSN|SRCH FOR|NO SRCH|DOC SCR|NO SCR|PHODOC|PT W/DXA') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'DEXAMETHASONE|DEXAMETHA') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), '(^|[^A-Za-z0-9_])FNA BX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BX BREAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])PERQ DEV([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BX PRST8([^A-Za-z0-9_]|$)|BRAIN BIOPSY|FLUOROGUIDE|(^|[^A-Za-z0-9_])FLUORO LOC([^A-Za-z0-9_]|$)|FLUORO EXAM OF|MR GUIDANCE|NEEDLE LOCALIZATION') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'MR SFTY|MR SAFETY|SET UP PORT|TRANSPORT PORT|MRI COMPATIBLE|HIGH DOSE CONTRAST MRI|MR CONTRAST|ECHOCARDIOGRAPHY CONTRAST') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'INTRVASC US|INTRAVASCULAR US|(^|[^A-Za-z0-9_])IV US([^A-Za-z0-9_]|$)|TRURL ABLT|LOW FREQUENCY NON-THERMAL|OSTEOGEN ULTRASOUND|DIATHERMY|PACHYMETRY|SERVICES OUTSIDE US') > 0)
    AND NOT (REGEXP_INSTR(UPPER(COMMONDESCRIPTION), 'TBS DXA CAL|DXA ORDERED') > 0)
),
rad_unmapped AS (
    SELECT DISTINCT modality_std, body_part_std, contrast_type_std, strength_views_std
    FROM study_std
    WHERE proc_code_std IS NULL
      AND modality_std IS NOT NULL
      AND body_part_std IS NOT NULL
      AND contrast_type_std IS NOT NULL
),
rad_patterns AS (
    SELECT
        r.*,
        CASE r.modality_std
            WHEN 'Computed Tomography' THEN '(^|[^A-Za-z0-9_])CT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])CAT SCAN([^A-Za-z0-9_]|$)'
            WHEN 'Magnetic Resonance' THEN '(^|[^A-Za-z0-9_])MRI([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])MR([^A-Za-z0-9_]|$)|FMRI|QMRCP'
            WHEN 'Magnetic Resonance Angiography (MA - Retired) / Magnetic Resonance' THEN '(^|[^A-Za-z0-9_])MRA([^A-Za-z0-9_]|$)|MR ANGIO|MRI ANGIO|MR ANG'
            WHEN 'Positron Emission Tomography (PET)' THEN '(^|[^A-Za-z0-9_])PET([^A-Za-z0-9_]|$)'
            WHEN 'Positron Emission Tomography (PET) / Computed Tomography' THEN 'PET.*CT|PET/CT'
            WHEN 'Ultrasound' THEN '(^|[^A-Za-z0-9_])US([^A-Za-z0-9_]|$)|ULTRASOUND|SONOGRAM|(^|[^A-Za-z0-9_])ECHO EXAM([^A-Za-z0-9_]|$)'
            WHEN 'Ultrasound / Duplex Doppler' THEN 'DUPLEX|DOPPLER'
            WHEN 'Ultrasound / Echocardiography' THEN '(^|[^A-Za-z0-9_])ECHO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TTE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TEE([^A-Za-z0-9_]|$)'
            WHEN 'Echocardiography (EC - Retired) / Ultrasound' THEN '(^|[^A-Za-z0-9_])ECHO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TTE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])TEE([^A-Za-z0-9_]|$)|ECHOCARDIOGRAPHY'
            WHEN 'Mammography' THEN 'MAMMO|MAMMOGRAM'
            WHEN 'Bone Densitometry (X-Ray)' THEN '(^|[^A-Za-z0-9_])DXA([^A-Za-z0-9_]|$)|BONE DENSIT|BONE MINERAL'
            WHEN 'Digital Radiography' THEN '(^|[^A-Za-z0-9_])XR([^A-Za-z0-9_]|$)|X-?RAY|RADIOGR'
            WHEN 'Computed Radiography' THEN '(^|[^A-Za-z0-9_])XR([^A-Za-z0-9_]|$)|X-?RAY|RADIOGR'
            WHEN 'Digital Radiography / Radio Fluoroscopy' THEN 'FLUORO|(^|[^A-Za-z0-9_])XR([^A-Za-z0-9_]|$)'
            WHEN 'Radio Fluoroscopy' THEN 'FLUORO'
            WHEN 'Nuclear Medicine' THEN 'NUCLEAR|SCINT|RADIONUCLIDE|PLANAR IMAG|PLANAR W/|PLANAR SING|PLANAR MULT|GATED HEART PLANAR|TUMOR IMAGING'
            WHEN 'X-Ray Angiography' THEN 'ANGIOGRAPH|ARTERIOGRAM|VENOGRAM'
            WHEN 'Single-Photon Emission Computed Tomography (ST - Retired) / Nuclear Medicine' THEN '(^|[^A-Za-z0-9_])SPECT([^A-Za-z0-9_]|$)|SINGLE PHOTON'
            WHEN 'Electrocardiography' THEN '(^|[^A-Za-z0-9_])ECG([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])EKG([^A-Za-z0-9_]|$)|ELECTROCARDIO'
            WHEN 'Electroencephalography' THEN '(^|[^A-Za-z0-9_])EEG([^A-Za-z0-9_]|$)|ELECTROENCEPH'
            ELSE NULL
        END AS modality_rx,
        CASE r.body_part_std
            WHEN 'Abdomen' THEN '(^|[^A-Za-z0-9_])ABD([^A-Za-z0-9_]|$)|ABDOMEN|ABDOMINAL|(^|[^A-Za-z0-9_])ABDO([^A-Za-z0-9_]|$)'
            WHEN 'Abdomen, Pelvis' THEN '(ABD|ABDOMEN).*(PELV|PELVIS)'
            WHEN 'Chest' THEN '(^|[^A-Za-z0-9_])CHEST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORAX([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])THORAC([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])LUNG([^A-Za-z0-9_]|$)'
            WHEN 'Chest, Abdomen' THEN 'CHEST.*ABD|THORAX.*ABD'
            WHEN 'Chest, Abdomen, Pelvis' THEN 'CHEST.*ABD.*PELV'
            WHEN 'Pelvis' THEN '(^|[^A-Za-z0-9_])PELV|PELVIS|PELVIC'
            WHEN 'Head' THEN '(^|[^A-Za-z0-9_])HEAD([^A-Za-z0-9_]|$)|HEAD/BRAIN|(^|[^A-Za-z0-9_])HD([^A-Za-z0-9_]|$)'
            WHEN 'Head, Neck' THEN '(HEAD|HD).*(NECK|NCK)|HEAD & NECK|(^|[^A-Za-z0-9_])HEAD([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NECK([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCK([^A-Za-z0-9_]|$)'
            WHEN 'Brain Stem' THEN 'BRAIN STEM|BRN STEM'
            WHEN 'Brain' THEN '(^|[^A-Za-z0-9_])BRAIN([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])BRN([^A-Za-z0-9_]|$)|CEREBRAL|HEAD/BRAIN'
            WHEN 'Neck' THEN '(^|[^A-Za-z0-9_])NECK([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCK([^A-Za-z0-9_]|$)'
            WHEN 'Intracranial' THEN 'INTRACRAN|(^|[^A-Za-z0-9_])ICR([^A-Za-z0-9_]|$)|BRAIN STEM|(^|[^A-Za-z0-9_])BRAIN([^A-Za-z0-9_]|$)|CEREBRAL|(^|[^A-Za-z0-9_])HEAD([^A-Za-z0-9_]|$)'
            WHEN 'Extracranial' THEN 'EXTRACRAN|CAROTID|(^|[^A-Za-z0-9_])NECK([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NCK([^A-Za-z0-9_]|$)|VERTEBRAL ART'
            WHEN 'Cervical Spine' THEN 'CERVICAL SPINE|(^|[^A-Za-z0-9_])C-?SPINE([^A-Za-z0-9_]|$)|NECK SPINE'
            WHEN 'Thoracic Spine, Lumbar Spine' THEN 'THORACOLUMBAR|THORACO.?LUMBAR|THORACOLMB'
            WHEN 'Lumbar Spine' THEN 'LUMBAR SPINE|(^|[^A-Za-z0-9_])L-?SPINE([^A-Za-z0-9_]|$)|L-S SPINE|LUMBOSACRAL'
            WHEN 'Lumbar Spine, Sacrum' THEN 'LUMBOSACRAL|LUMB.*SACR|L-S SPINE'
            WHEN 'Spine' THEN '(^|[^A-Za-z0-9_])SPINE([^A-Za-z0-9_]|$)|SPINAL|VERTEBR|TRUNK SPINE|ENTIRE SPI'
            WHEN 'Sacrum' THEN '(^|[^A-Za-z0-9_])SACRUM([^A-Za-z0-9_]|$)|SACRAL'
            WHEN 'Sacrum, Coccyx' THEN 'SACRUM TAILBONE|SACRUM.*COCCYX'
            WHEN 'Coccyx' THEN 'COCCYX|TAILBONE'
            WHEN 'Sacroiliac Joint' THEN 'SACROILIAC|(^|[^A-Za-z0-9_])SI JOINTS?([^A-Za-z0-9_]|$)'
            WHEN 'Shoulder' THEN 'SHOULDER'
            WHEN 'Elbow' THEN 'ELBOW'
            WHEN 'Wrist' THEN 'WRIST'
            WHEN 'Hand' THEN '(^|[^A-Za-z0-9_])HAND([^A-Za-z0-9_]|$)'
            WHEN 'Fingers' THEN 'FINGER'
            WHEN 'Thumb' THEN 'THUMB'
            WHEN 'Forearm' THEN 'FOREARM'
            WHEN 'Humerus / Upper Arm' THEN 'HUMERUS|UPPER ARM|(^|[^A-Za-z0-9_])ARM INFANT([^A-Za-z0-9_]|$)'
            WHEN 'Clavicle' THEN 'CLAVICLE|COLLAR BONE'
            WHEN 'Scapula' THEN 'SCAPULA|SHOULDER BLADE'
            WHEN 'Acromioclavicular Joints' THEN 'ACROMIOCLAV|(^|[^A-Za-z0-9_])AC JOINT|STRENOCLAVIC'
            WHEN 'Hip' THEN '(^|[^A-Za-z0-9_])HIPS?([^A-Za-z0-9_]|$)'
            WHEN 'Femur' THEN 'FEMUR|FEMORAL|(^|[^A-Za-z0-9_])FEM([^A-Za-z0-9_]|$)|THIGH'
            WHEN 'Knee' THEN 'KNEES?'
            WHEN 'Leg' THEN '(^|[^A-Za-z0-9_])LEG([^A-Za-z0-9_]|$)|LOWER LEG|LEG INFANT'
            WHEN 'Calf' THEN '(^|[^A-Za-z0-9_])CALF([^A-Za-z0-9_]|$)'
            WHEN 'Thigh' THEN 'THIGH'
            WHEN 'Tibia, Fibula' THEN 'TIBIA.*FIBULA|TIB.*FIB'
            WHEN 'Ankle' THEN 'ANKLE'
            WHEN 'Foot' THEN '(^|[^A-Za-z0-9_])FOOT([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])FEET([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HEEL([^A-Za-z0-9_]|$)'
            WHEN 'Toes' THEN '(^|[^A-Za-z0-9_])TOE'
            WHEN 'Upper Extremity' THEN 'UPPER EXTREM|UPPR EXTREM|UPR EXTR|UPR EXTRM|UPPER EXT|JOINT UPR EXTR|JNT OF UPR|JOINT UPR'
            WHEN 'Lower Extremity' THEN 'LOWER EXTREM|LWR EXTREM|LWR EXTR|LOWER EXT|JOINT LWR EXTR|JNT OF LWR|JOINT LWR|LWR EXTRMTY'
            WHEN 'Upper Extremity (Vascular)' THEN '(UPPER EXTREM|UPR EXTR).*(ARTER|VEN|VASC|ANGIO)'
            WHEN 'Lower Extremity (Vascular)' THEN '(LOWER EXTREM|LWR EXTR).*(ARTER|VEN|VASC|ANGIO)'
            WHEN 'Breast' THEN 'BREAST|BREASTS|(^|[^A-Za-z0-9_])BRST([^A-Za-z0-9_]|$)|MAMMARY|MAMMO'
            WHEN 'Heart' THEN '(^|[^A-Za-z0-9_])HEART([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])HRT([^A-Za-z0-9_]|$)|CARDIAC|(^|[^A-Za-z0-9_])CARD([^A-Za-z0-9_]|$)|MYOCARD|HT MRI|CORONARY'
            WHEN 'Aorta' THEN 'AORTA|AORTIC'
            WHEN 'Carotid' THEN 'CAROTID'
            WHEN 'Carotid, Neck' THEN 'CAROTID'
            WHEN 'Liver' THEN 'LIVER|HEPATIC'
            WHEN 'Kidney' THEN 'KIDNEY|RENAL|(^|[^A-Za-z0-9_])K TRANSPL([^A-Za-z0-9_]|$)'
            WHEN 'Gallbladder' THEN 'GALLBLADDER|BILIARY'
            WHEN 'Pancreas' THEN 'PANCREA'
            WHEN 'Spleen' THEN 'SPLEEN|SPLENIC'
            WHEN 'Liver, Gallbladder, Pancreas' THEN 'HEPATOBILIARY|LIVER.*GALLBLADDER|BILE DUCTS?/PANCREAS'
            WHEN 'Thyroid' THEN 'THYROID'
            WHEN 'Thyroid, Neck' THEN 'THYROID'
            WHEN 'Parathyroid' THEN 'PARATHYRO|PARATHYRD'
            WHEN 'Prostate / Rectal' THEN 'PROSTATE|PRST8|RECTAL|RECTUM|TRANSRECTAL'
            WHEN 'Uterus' THEN '(^|[^A-Za-z0-9_])UTER|UTERINE'
            WHEN 'Transvaginal' THEN 'TRANSVAG|VAGINAL'
            WHEN 'Scrotal / Testicular' THEN 'SCROT|TESTIC'
            WHEN 'Eye / Orbit' THEN '(^|[^A-Za-z0-9_])EYE([^A-Za-z0-9_]|$)|ORBIT|(^|[^A-Za-z0-9_])ORBT([^A-Za-z0-9_]|$)|OCULAR|EAR/FOSSA'
            WHEN 'Face' THEN '(^|[^A-Za-z0-9_])FACE([^A-Za-z0-9_]|$)|FACIAL|(^|[^A-Za-z0-9_])FAC([^A-Za-z0-9_]|$)|MAXILLOFACIAL|MAXFAC'
            WHEN 'Facial Bones, Sinuses' THEN 'FACIAL BONES|MAXILLOFACIAL|(FACIAL|FAC).*SINUS'
            WHEN 'Sinuses' THEN 'SINUS|NASAL'
            WHEN 'Mandible' THEN 'MANDIBLE|(^|[^A-Za-z0-9_])JAW([^A-Za-z0-9_]|$)'
            WHEN 'Temporomandibular Joint' THEN '(^|[^A-Za-z0-9_])TMJ([^A-Za-z0-9_]|$)|TEMPOROMAND|JAW JOINT'
            WHEN 'Mastoids' THEN 'MASTOID'
            WHEN 'Temporal Bone' THEN 'TEMPORAL BONE|TEMP BONE'
            WHEN 'Skull' THEN '(^|[^A-Za-z0-9_])SKULL([^A-Za-z0-9_]|$)'
            WHEN 'Internal Auditory Canal' THEN 'INTERNAL AUDITORY|AUDITORY CANAL|(^|[^A-Za-z0-9_])IAC([^A-Za-z0-9_]|$)'
            WHEN 'Pituitary' THEN 'PITUITARY|SELLA'
            WHEN 'Sternum' THEN 'STERNUM|BREASTBONE'
            WHEN 'Retroperitoneum' THEN 'RETROPERITONE'
            WHEN 'Spinal Canal' THEN 'SPINAL CANAL|SPINAL CORD'
            WHEN 'Brachial Plexus' THEN 'BRACHIAL PLEXUS|BRACHPLEX'
            WHEN 'Whole Body' THEN 'WHOLE BODY|FULL BODY|WHOLBODY|WHOLEBOD'
            WHEN 'Torso' THEN 'TORSO|TRUNK'
            WHEN 'Orbit, Face, Neck' THEN '(ORBT|ORBIT).*(FAC|FACE).*(NCK|NECK)'
            ELSE NULL
        END AS body_part_rx,
        CASE r.contrast_type_std
            WHEN 'With and Without Contrast' THEN 'W/O ?& ?W/DYE|W/O ?AND ?W/DYE|W/O ?& ?W/CNTR|W/O ?AND ?W/CONTRAST|WITHOUT AND WITH CONTRAST|WITH AND WITHOUT CONTRAST|W/O CNTR FLWD CNTR|WO CNTRST FLWD CNTRST|W/O CONT FLWD CNTR|(^|[^A-Za-z0-9_])W OR W/O DYE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])W OR W/O CNTR([^A-Za-z0-9_]|$)|W/WO DYE|(^|[^A-Za-z0-9_])WWO([^A-Za-z0-9_]|$)'
            WHEN 'Without Contrast' THEN 'W/O DYE|W/O CNTR|W/O CONT|(^|[^A-Za-z0-9_])WO DYE([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO CNTR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])WO([^A-Za-z0-9_]|$)|WITHOUT CONTRAST|WITHOUT DYE|(^|[^A-Za-z0-9_])NO CNTR([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])NO CONTRAST([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C-[A-Za-z0-9_]'
            WHEN 'With Contrast' THEN 'W/DYE|(^|[^A-Za-z0-9_])W DYE([^A-Za-z0-9_]|$)|W/CNTR|W/CONTRAST|WITH CONTRAST|WITH DYE|W/CAD|(^|[^A-Za-z0-9_])C\\+[A-Za-z0-9_]'
            ELSE NULL
        END AS contrast_rx,
        CASE r.contrast_type_std
            WHEN 'Without Contrast' THEN 'W/O ?& ?W/DYE|W/O ?AND ?W/DYE|W/O ?& ?W/CNTR|WITHOUT AND WITH|WITH AND WITHOUT|W/O CNTR FLWD CNTR|WO CNTRST FLWD CNTRST|W/O CONT FLWD CNTR|W OR W/O|W/WO DYE|(^|[^A-Za-z0-9_])WWO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C-/C\\+[A-Za-z0-9_]|(^|[^A-Za-z0-9_])C-\\+[A-Za-z0-9_]'
            WHEN 'With Contrast' THEN 'W/O ?& ?W/DYE|W/O ?AND ?W/DYE|W/O ?& ?W/CNTR|WITHOUT AND WITH|WITH AND WITHOUT|W/O CNTR FLWD CNTR|WO CNTRST FLWD CNTRST|W/O CONT FLWD CNTR|W OR W/O|W/WO DYE|(^|[^A-Za-z0-9_])WWO([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])C-/C\\+[A-Za-z0-9_]'
            ELSE NULL
        END AS contrast_exclude_rx,
        CASE
            WHEN r.modality_std NOT IN ('Digital Radiography', 'Computed Radiography', 'Digital Radiography / Radio Fluoroscopy', 'Bone Densitometry (X-Ray)') THEN NULL
            WHEN r.strength_views_std IS NULL THEN NULL
            WHEN r.strength_views_std = '2 Views' THEN '(^|[^A-Za-z0-9_])2 VIEWS?([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])2VWS([^A-Za-z0-9_]|$)|(^|[^A-Za-z0-9_])2 VW([^A-Za-z0-9_]|$)|UNI 2 VIEW|BI 2 VIEW|RIBS UNI 2|2VW'
            WHEN r.strength_views_std = '2 or 3 Views' THEN '2-3 VIEWS?|2-3 VW|2/3 VWS|2/3 VW|UNI 2-3 VIEW|BI 2/3'
            WHEN r.strength_views_std = '3 or 4 Views' THEN '3-4 VIEWS?|3/4 VWS|3/4 VW|BI 3-4 VIEW'
            ELSE NULL
        END AS views_rx
    FROM rad_unmapped r
),
combo_matches AS (
    SELECT
        p.modality_std,
        p.body_part_std,
        p.contrast_type_std,
        p.strength_views_std,
        NULLIF(LISTAGG(DISTINCT SPLIT_PART(cpt.PROCEDURECODE, ',', 1), ',')
            WITHIN GROUP (ORDER BY SPLIT_PART(cpt.PROCEDURECODE, ',', 1)), '') AS probable_cpt_code
    FROM rad_patterns p
    LEFT JOIN cpt_clean cpt
           ON p.modality_rx IS NOT NULL
          AND p.body_part_rx IS NOT NULL
          AND p.contrast_rx IS NOT NULL
          AND REGEXP_INSTR(cpt.DESC_U, p.modality_rx) > 0
          AND REGEXP_INSTR(cpt.DESC_U, p.body_part_rx) > 0
          AND REGEXP_INSTR(cpt.DESC_U, p.contrast_rx) > 0
          AND (p.contrast_exclude_rx IS NULL OR NOT (REGEXP_INSTR(cpt.DESC_U, p.contrast_exclude_rx) > 0))
          AND (p.views_rx IS NULL OR REGEXP_INSTR(cpt.DESC_U, p.views_rx) > 0)
          AND NOT (
                (p.body_part_std = 'Brain' AND REGEXP_INSTR(cpt.DESC_U, 'BRAIN STEM|BRN STEM') > 0)
             OR (p.body_part_std = 'Neck'  AND REGEXP_INSTR(cpt.DESC_U, 'NECK SPINE|ORBT/FAC/NCK|ORBIT/FACE/NECK') > 0)
          )
    GROUP BY p.modality_std, p.body_part_std, p.contrast_type_std, p.strength_views_std
)
-- ============================================================================
-- Final output: only the columns of MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.RADIOLOGY
-- (gold ID is a gold-only surrogate key and is not produced).
-- cpt_code prefers a code embedded in study_name (study_std.proc_code_std),
-- else the probable code inferred from modality/body part/contrast/views.
-- ============================================================================
SELECT
    r.ndid,
    r.encounterid,
    r.enc_date,
    r.img_date,
    r.result_date,
    r.study_name,
    s.modality_std                                   AS img_modality,
    s.body_part_std                                  AS img_body_part,
    s.contrast_type_std                              AS img_contrast_type,
    s.tracer_name_std                                AS img_tracer_name,
    COALESCE(s.proc_code_std, m.probable_cpt_code)   AS cpt_code,
    r.img_report_status,
    r.img_report_text,
    r.img_finding
FROM BRONZE.RGD_GOLD_AD.RADIOLOGY r
LEFT JOIN study_std s
       ON r.study_name = s.study_name
LEFT JOIN combo_matches m
       ON s.modality_std      = m.modality_std
      AND s.body_part_std     = m.body_part_std
      AND s.contrast_type_std = m.contrast_type_std
      AND EQUAL_NULL(s.strength_views_std, m.strength_views_std)
;
