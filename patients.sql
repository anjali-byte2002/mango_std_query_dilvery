-- =====================================================================
-- PATIENTS standardization - logic as used to build
-- MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.PATIENTS
--
-- Lineage (verified on all 119,415 gold patients, 1:1):
--   gold.NDID -> BRONZE.RGD_GOLD_AD.PATIENTS.SOURCE_UDM_INC_ID
--             -> BRONZE.RGD_UDM_SILVER.PATIENTS.UDM_INC_ID
--   gold GENDER          = GENDER_HL7_STD
--   gold RACE            = PAT_RACE_STD
--   gold ETHNICITY       = PAT_ETHNICITY_STD
--   gold MARITAL_STATUS  = PAT_MARITAL_STATUS_STD
--   gold DECEASED_STATUS = PAT_DECEASED_STATUS_STD
--
-- Steps 1, 2B, 3B, 4, 5 are the provided queries, translated from MySQL to
-- Snowflake with the SAME logic. Steps 2A and 3A are NOT in the provided
-- queries; they were inferred from the data and reproduce gold exactly
-- (race 1,308/1,308 rows; ethnicity single-code/name rows 100%).
-- rgd_udm_silver.patient_demographics does not exist; all steps read
-- BRONZE.RGD_UDM_SILVER.PATIENTS.
--
-- Output columns are limited to those present in the gold PATIENTS table.
-- Not output (no gold column): GENDER_CDISC_STD, GENDER_OMOP_STD,
-- GENDER_OMOP_CONCEPT_ID, PAT_RACE_CODE_STD, PAT_ETHNICITY_CODE_STD.
-- Raw columns are read as inputs only.
-- All statements are read-only SELECTs.
-- =====================================================================


-- ---------------------------------------------------------------------
-- STEP 1: Gender -> HL7 value (gold GENDER)
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN LOWER(TRIM(gender)) IN ('male', 'm')                       THEN 'Male'
        WHEN LOWER(TRIM(gender)) IN ('female', 'f')                     THEN 'Female'
        WHEN LOWER(TRIM(gender)) LIKE 'oth%' OR LOWER(TRIM(gender)) LIKE 'x%'
          OR LOWER(TRIM(gender)) LIKE 'ambi%'                           THEN 'Other'
        WHEN LOWER(TRIM(gender)) LIKE 'u%'                              THEN 'Unknown'
        WHEN gender IS NULL OR TRIM(gender) = ''                        THEN 'Unknown'
        ELSE 'NS'
    END                                                                 AS gender
FROM BRONZE.RGD_UDM_SILVER.PATIENTS;


-- ---------------------------------------------------------------------
-- STEP 2A (inferred, not in provided queries): Race lookup on CDC race table
-- code match first, then name match; blank race -> 'Unknown'
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN rc.race IS NOT NULL                                        THEN TRIM(rc.race)
        WHEN rn.race IS NOT NULL                                        THEN TRIM(rn.race)
        WHEN p.pat_race IS NULL OR TRIM(p.pat_race) = ''                THEN 'Unknown'
        ELSE 'NS'                                                       -- handed to step 2B
    END                                                                 AS race
FROM BRONZE.RGD_UDM_SILVER.PATIENTS p
LEFT JOIN UDM.SEMANTICS.RACE rc
       ON TRIM(rc.code) = TRIM(p.pat_race_code)
LEFT JOIN UDM.SEMANTICS.RACE rn
       ON LOWER(TRIM(rn.race)) = LOWER(TRIM(p.pat_race));


-- ---------------------------------------------------------------------
-- STEP 2B (provided query 2): clean-up of race values left as 'NS'
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN LOWER(p.pat_race) IN (
            'white','caucasian','caucasian/white','wwhite','whtie','wnite','whiet','whiite',
            'whitte','whtte','whjite','wjhite','wjote','wgite','whgite','whiteq','whte',
            'hungarian','moore','white/unsure','white,english','white,declined to specify',
            'white,english,declined to specify','english,declined to specify',
            'white,other race','european,english,cherokee,italian,polish')
            THEN 'White'
        WHEN LOWER(p.pat_race) IN (
            'black or african american','african american','african america',
            'afrcan american','african americian','african amercian',
            'african american/black','african american & caucasian','somalia',
            'black/white','black & hispanic','black/asian','black and sicilian',
            'black or african american (biracial)','black/white/indian',
            'black,declined to specify','black,other race',
            'black or african american,native hawaiian or other pacific islander',
            'black or african american,white','black or african american,white,black',
            'black or african american,declined to specify','african american,white',
            'african american,other race','african american,declined to specify',
            'african american,black')
            THEN 'Black or African American'
        WHEN LOWER(p.pat_race) IN (
            'american indian or alaska nati','american indian or alaskan native',
            'native american indian','native american','indian',
            'white/american indian','white/black/american indian','native/white',
            'white,american indian or alaska native','white/spanish american indian',
            'white,spanish american indian')
            THEN 'American Indian or Alaska Native'
        WHEN LOWER(p.pat_race) IN (
            'east indian','asian/indian','sikh','usikh',
            'white/asian','asian/white','white,asian',
            'white,american indian or alaska native,asian')
            THEN 'Asian'
        WHEN LOWER(p.pat_race) IN ('pacific islander')
            THEN 'Native Hawaiian or Other Pacific Islander'
        WHEN LOWER(p.pat_race) IN (
            'arabic','arab-palestinan','white/arabic','middle eastern',
            'other race~arabic','other race/pakistani',
            'other race/turkish','other race/hindu')
            THEN 'Middle Eastern or North African'
        WHEN LOWER(p.pat_race) IN (
            'hispanic','hispanic-puerto rican','hispanic/white','white/hispanic',
            'white/puerto rican','white & puerto rican','latina',
            'puerto rican','white/black','other race,declined to specify')
            THEN 'Other Race'
        WHEN LOWER(p.pat_race) IN (
            'unreported/refused to report','declined to specify','patient declined',
            'unspecified','state prohibited','unknown','unkown','uknown','unknow',
            'unkonown','unknownc','declined','none-other','n/a',
            'na@dent.com','donotemail@dent.com','20181227@dentinstitue.com',
            'kath_lean1@yahoo.com','mrschowski@aol.com','ekwilos@hotmail.com',
            'e','w','h','o','u','c','r','osco')
            THEN 'UNK'
        ELSE 'NS'                                                       -- incl. mixed / multiracial
    END                                                                 AS race
FROM BRONZE.RGD_UDM_SILVER.PATIENTS p
WHERE p.pat_race_code_std = 'NS' OR p.pat_race_std = 'NS';


-- ---------------------------------------------------------------------
-- STEP 3A (inferred, not in provided queries): single ethnicity code / name
-- code match, then name match (trimmed), then declined/unknown -> 'Unknown'
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN ec.ethnicity IS NOT NULL                                   THEN TRIM(ec.ethnicity)
        WHEN en.ethnicity IS NOT NULL                                   THEN TRIM(en.ethnicity)
        WHEN NULLIF(TRIM(p.pat_ethnicity), '') IS NULL
         AND NULLIF(TRIM(p.pat_ethnicity_code), '') IS NULL             THEN 'Unknown'
        WHEN UPPER(TRIM(p.pat_ethnicity_code)) = 'ASKU'
          OR LOWER(TRIM(p.pat_ethnicity)) IN ('declined', 'unknown', 'patient declined',
                                              'declined to specify', 'refused to report')
                                                                        THEN 'Unknown'
        ELSE 'NS'
    END                                                                 AS ethnicity
FROM BRONZE.RGD_UDM_SILVER.PATIENTS p
LEFT JOIN UDM.SEMANTICS.ETHNICITY ec
       ON TRIM(ec.code) = TRIM(p.pat_ethnicity_code)
LEFT JOIN UDM.SEMANTICS.ETHNICITY en
       ON LOWER(TRIM(en.ethnicity)) = LOWER(TRIM(p.pat_ethnicity))
WHERE COALESCE(p.pat_ethnicity_code, '') NOT LIKE '%,%';


-- ---------------------------------------------------------------------
-- STEP 3B (provided query 3): comma-separated ethnicity codes
-- JSON_TABLE / GROUP_CONCAT (MySQL) replaced by SPLIT_TO_TABLE / LISTAGG
-- ---------------------------------------------------------------------
WITH split_codes AS (
    SELECT
        a.pat_ethnicity,
        a.pat_ethnicity_code,
        TRIM(j.value)                                                   AS ethnicity_code
    FROM BRONZE.RGD_UDM_SILVER.PATIENTS a,
         LATERAL SPLIT_TO_TABLE(a.pat_ethnicity_code, ',') j
    WHERE a.pat_ethnicity_code IS NOT NULL
      AND a.pat_ethnicity_code <> ''
      AND a.pat_ethnicity_code LIKE '%,%'
),
ethnicity_mapping AS (
    SELECT
        sc.pat_ethnicity_code,
        CASE
            WHEN LISTAGG(DISTINCT e.ethnicity, ' / ') IS NULL
             AND sc.pat_ethnicity_code LIKE '%ASKU%'                    THEN 'Unknown'
            ELSE COALESCE(LISTAGG(DISTINCT e.ethnicity, ' / '), 'NS')
        END                                                             AS ethnicity
    FROM split_codes sc
    LEFT JOIN UDM.SEMANTICS.ETHNICITY e
           ON TRIM(sc.ethnicity_code) = e.code
    GROUP BY sc.pat_ethnicity, sc.pat_ethnicity_code
)
SELECT DISTINCT
    e.ethnicity
FROM BRONZE.RGD_UDM_SILVER.PATIENTS p
JOIN ethnicity_mapping e
  ON p.pat_ethnicity_code = e.pat_ethnicity_code;


-- ---------------------------------------------------------------------
-- STEP 4 (provided query 4): deceased status
-- original "pat_deceased_status = ('0','N')" is invalid; IN is the intent
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN pat_deceased_status IN ('1', 'Y') OR deceased_date IS NOT NULL THEN 'Y'
        WHEN pat_deceased_status IN ('0', 'N')                          THEN 'N'
        WHEN pat_deceased_status IS NULL                                THEN 'N'
        ELSE 'NS'
    END                                                                 AS deceased_status
FROM BRONZE.RGD_UDM_SILVER.PATIENTS;


-- ---------------------------------------------------------------------
-- STEP 5 (provided query 5): marital status
-- ---------------------------------------------------------------------
SELECT DISTINCT
    CASE
        WHEN UPPER(TRIM(pat_marital_status)) = 'SEPARATED'              THEN 'Separated'
        WHEN UPPER(TRIM(pat_marital_status)) = 'DIVORCED'               THEN 'Divorced'
        WHEN UPPER(TRIM(pat_marital_status)) = 'MARRIED'                THEN 'Married'
        WHEN UPPER(TRIM(pat_marital_status)) = 'SINGLE'                 THEN 'Single'
        WHEN UPPER(TRIM(pat_marital_status)) = 'WIDOWED'                THEN 'Widowed'
        WHEN UPPER(TRIM(pat_marital_status)) = 'COMMON LAW'             THEN 'Common law'
        WHEN UPPER(TRIM(pat_marital_status)) = 'LIVING TOGETHER'        THEN 'Living together'
        WHEN UPPER(TRIM(pat_marital_status)) IN ('DOMESTIC PARTNER', 'PARTNER')
                                                                        THEN 'Domestic partner'
        WHEN UPPER(TRIM(pat_marital_status)) = 'REGISTERED DOMESTIC PARTNER'
                                                                        THEN 'Registered domestic partner'
        WHEN UPPER(TRIM(pat_marital_status)) IN ('LEGALLY SEPARATED', 'LEGALLY SEPERATED')
                                                                        THEN 'Legally Separated'
        WHEN UPPER(TRIM(pat_marital_status)) = 'ANNULLED'               THEN 'Annulled'
        WHEN UPPER(TRIM(pat_marital_status)) = 'INTERLOCUTORY'          THEN 'Interlocutory'
        WHEN UPPER(TRIM(pat_marital_status)) = 'UNMARRIED'              THEN 'Unmarried'
        WHEN UPPER(TRIM(pat_marital_status)) = 'UNKNOWN'                THEN 'Unknown'
        WHEN UPPER(TRIM(pat_marital_status)) = 'OTHER'                  THEN 'Other'
        WHEN UPPER(TRIM(pat_marital_status)) = 'UNREPORTED'             THEN 'Unreported'
        WHEN TRIM(pat_marital_status) = '' OR pat_marital_status IS NULL THEN 'Unknown'
        ELSE 'NS'
    END                                                                 AS marital_status
FROM BRONZE.RGD_UDM_SILVER.PATIENTS;


-- ---------------------------------------------------------------------
-- STEP 6: Gold projection -> MANGO_DELIVERY_GOLD_AD_MCI.PATIENTS columns
-- Not reproduced here (no rule in the provided queries):
--   * PATIENT_REGION (state -> US Census region mapping)
--   * gold NULLs all demographics for athenapractice patients (8,380) and
--     marital/race/ethnicity/deceased for 12,598 ecw patients
--   * gold ID (gold-only surrogate key)
-- ---------------------------------------------------------------------
SELECT
    s.ndid,
    s.registration_date,
    s.dob                                   AS year_of_birth,       -- DOB holds the birth year
    s.gender_hl7_std                        AS gender,
    s.pat_race_std                          AS race,
    s.pat_ethnicity_std                     AS ethnicity,
    s.pat_marital_status_std                AS marital_status,
    s.pat_state                             AS patient_state,
    s.pat_deceased_status_std               AS deceased_status,
    s.deceased_date                         AS death_date
FROM BRONZE.RGD_GOLD_AD.PATIENTS r
JOIN BRONZE.RGD_UDM_SILVER.PATIENTS s
  ON s.udm_inc_id = r.source_udm_inc_id;
