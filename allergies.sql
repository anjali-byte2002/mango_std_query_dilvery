-- =====================================================================
-- ALLERGIES standardization - logic as used to build
-- MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.ALLERGIES
--
-- Lineage (verified on 94,619 traceable rows, >98% exact match):
--   BRONZE.RGD_UDM_SILVER.ALLERGIES (*_STD columns)
--     -> gold ALLERGEN_NAME / ALLERGEN_CODE / ALLERGEN_CODING_SYSTEM      = ALLERGEN_*_STD
--     -> gold ALLERGY_REACTION_NAME / _CODE / _CODING_SYSTEM              = ALLERGY_REACTION_*_STD
--     -> gold ALLERGY_NAME_FULL                                           = raw ALLERGEN_NAME
--     -> gold ALLERGY_REACTION_NAME_FULL                                  = raw ALLERGY_REACTION_NAME
--
-- Steps 1-4 are the original standardization queries, translated from MySQL to
-- Snowflake with the SAME matching logic (no fixes applied). Step 5 is the gold
-- projection. All statements are read-only SELECTs.
-- Output columns are limited to those present in
-- MANGO_SCIENCES.MANGO_DELIVERY_GOLD_AD_MCI.ALLERGIES: std values are returned
-- under the gold names, raw names under *_FULL. Raw codes / raw coding systems
-- and *_STD names are not gold columns, so they are no longer output (they are
-- still read as join/filter inputs where the logic needs them).
-- Lookups: UDM.SEMANTICS.SNOMED, BRONZE.FDB.RNDC14_NDC_MSTR,
--          BRONZE.FDB.REVDCS0_RXN_CONCEPT_SOURCE, BRONZE.FDB.REVDCD0_RXN_CONCEPT_DESC
-- =====================================================================


-- ---------------------------------------------------------------------
-- STEP 1: Allergen -> RXNORM / NDC / SNOMED
-- ---------------------------------------------------------------------
WITH snomed_max AS (
    SELECT conceptid, MAX(id) AS latest_snomed_id          -- id is TEXT: max is lexical, as in original
    FROM UDM.SEMANTICS.SNOMED
    WHERE active = '1'
    GROUP BY conceptid
),
rx_max AS (
    SELECT evd_rxn_rxcui, MAX(evd_rxn_concept_source_key) AS latest_rx_id
    FROM BRONZE.FDB.REVDCS0_RXN_CONCEPT_SOURCE
    GROUP BY evd_rxn_rxcui
)
SELECT DISTINCT
    a.allergen_name                                                 AS allergy_name_full,
    COALESCE(rxdesc.evd_rxn_str, ndc.bn, s.term, 'NS')              AS allergen_name,
    COALESCE(rx.evd_rxn_rxcui, ndc.ndc, s.conceptid, 'NS')          AS allergen_code,
    CASE
        WHEN rx.evd_rxn_rxcui IS NOT NULL AND ndc.ndc IS NULL AND s.conceptid IS NULL THEN 'RXNORM'
        WHEN ndc.ndc IS NOT NULL AND rx.evd_rxn_rxcui IS NULL AND s.conceptid IS NULL THEN 'NDC'
        WHEN s.conceptid IS NOT NULL AND rx.evd_rxn_rxcui IS NULL AND ndc.ndc IS NULL THEN 'SNOMED'
        ELSE 'NS'
    END                                                             AS allergen_coding_system
FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a
LEFT JOIN snomed_max sm
       ON a.allergen_code = sm.conceptid
LEFT JOIN UDM.SEMANTICS.SNOMED s
       ON sm.conceptid = s.conceptid AND s.id = sm.latest_snomed_id
LEFT JOIN BRONZE.FDB.RNDC14_NDC_MSTR ndc
       ON REPLACE(TRIM(a.allergen_code), '_', '') = ndc.ndc
LEFT JOIN rx_max rxm
       ON rxm.evd_rxn_rxcui = TRIM(a.allergen_code)
LEFT JOIN BRONZE.FDB.REVDCS0_RXN_CONCEPT_SOURCE rx
       ON rx.evd_rxn_rxcui = TRIM(a.allergen_code)
      AND rx.evd_rxn_concept_source_key = rxm.latest_rx_id
LEFT JOIN BRONZE.FDB.REVDCD0_RXN_CONCEPT_DESC rxdesc
       ON rx.evd_rxn_concept_source_key = rxdesc.evd_rxn_concept_source_key
WHERE a.allergen_code IS NOT NULL
  AND a.allergen_code <> '';


-- ---------------------------------------------------------------------
-- STEP 2: Reaction by CODE -> SNOMED
-- ---------------------------------------------------------------------
WITH snomed_max AS (
    SELECT conceptid, MAX(id) AS latest_snomed_id
    FROM UDM.SEMANTICS.SNOMED
    WHERE active = '1'
    GROUP BY conceptid
)
SELECT DISTINCT
    a.allergy_reaction_name                                 AS allergy_reaction_name_full,
    s.term                                                  AS allergy_reaction_name,
    s.conceptid                                             AS allergy_reaction_code,
    CASE WHEN s.conceptid IS NOT NULL THEN 'SNOMED' END     AS allergy_reaction_coding_system
FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a
LEFT JOIN snomed_max sm
       ON a.allergy_reaction_code = sm.conceptid
LEFT JOIN UDM.SEMANTICS.SNOMED s
       ON a.allergy_reaction_code = s.conceptid AND s.id = sm.latest_snomed_id
WHERE a.allergy_reaction_code IS NOT NULL
  AND a.allergy_reaction_code <> '';


-- ---------------------------------------------------------------------
-- STEP 3: Reaction by NAME -> SNOMED  (only rows not standardized by step 2)
-- Original matches on any SNOMED description (no active / latest filter).
-- ---------------------------------------------------------------------
SELECT DISTINCT
    a.allergy_reaction_name                                 AS allergy_reaction_name_full,
    COALESCE(s.term, 'NS')                                  AS allergy_reaction_name,
    COALESCE(s.conceptid, 'NS')                             AS allergy_reaction_code,
    CASE WHEN s.conceptid IS NOT NULL THEN 'SNOMED' ELSE 'NS' END
                                                            AS allergy_reaction_coding_system
FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a
LEFT JOIN UDM.SEMANTICS.SNOMED s
       ON LOWER(s.term) LIKE LOWER(a.allergy_reaction_name)
WHERE (a.allergy_reaction_name_std IS NULL OR a.allergy_reaction_name_std = 'NS')  -- source filter (input only)
  AND a.allergy_reaction_name IS NOT NULL
  AND a.allergy_reaction_name <> '';


-- ---------------------------------------------------------------------
-- STEP 4: Reaction with comma-separated CODES -> split, map each to SNOMED
-- Original referenced kinsula_leq.allergies, but BRONZE.KINSULA_LEQ.ALLERGIES is a raw
-- EHR table with no allergy_reaction_* columns, so it is pointed at silver here.
-- NOTE: in silver the 24.6K comma-code rows still have NULL/'NS' std values,
-- i.e. this step was NOT applied to the data that feeds gold.
-- JSON_TABLE (MySQL) replaced by SPLIT_TO_TABLE.
-- ---------------------------------------------------------------------
WITH snomed_max AS (
    SELECT conceptid, MAX(id) AS latest_snomed_id
    FROM UDM.SEMANTICS.SNOMED
    WHERE active = '1'
    GROUP BY conceptid
),
split_codes AS (
    SELECT
        a.allergy_reaction_name,
        a.allergy_reaction_code                             AS original_code,
        a.allergy_reaction_coding_system,
        TRIM(j.value)                                       AS split_code
    FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a,
         LATERAL SPLIT_TO_TABLE(a.allergy_reaction_code, ',') j
    WHERE a.allergy_reaction_code IS NOT NULL
      AND a.allergy_reaction_code <> ''
      AND a.allergy_reaction_code LIKE '%,%'
),
snomed_mapped AS (
    SELECT DISTINCT
        sc.original_code,
        sc.split_code,
        COALESCE(s.conceptid, 'NS')                         AS allergy_reaction_code_std,
        sc.allergy_reaction_name,
        COALESCE(s.term, 'NS')                              AS allergy_reaction_name_std,
        sc.allergy_reaction_coding_system,
        CASE WHEN s.conceptid IS NOT NULL THEN 'SNOMED' ELSE 'NS' END
                                                            AS allergy_reaction_coding_system_std
    FROM split_codes sc
    LEFT JOIN snomed_max sm
           ON TRIM(sc.split_code) = sm.conceptid
    LEFT JOIN UDM.SEMANTICS.SNOMED s
           ON sc.split_code = s.conceptid AND s.id = sm.latest_snomed_id
)
SELECT DISTINCT
    a.allergy_reaction_name                     AS allergy_reaction_name_full,
    sm.allergy_reaction_name_std                AS allergy_reaction_name,
    sm.allergy_reaction_code_std                AS allergy_reaction_code,
    sm.allergy_reaction_coding_system_std       AS allergy_reaction_coding_system
FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a
JOIN snomed_mapped sm
  ON a.allergy_reaction_code = sm.original_code;


-- ---------------------------------------------------------------------
-- STEP 5: Gold projection -> MANGO_DELIVERY_GOLD_AD_MCI.ALLERGIES columns
-- (standardized values replace the coded columns; raw names kept in *_FULL)
-- ---------------------------------------------------------------------
SELECT
    a.ndid,
    a.eid                                   AS encounterid,
    a.allergy_id                            AS allergyid,
    a.allergy_onset_date,
    a.allergy_end_date,
    a.allergen_name_std                     AS allergen_name,
    a.allergen_code_std                     AS allergen_code,
    a.allergen_coding_system_std            AS allergen_coding_system,
    a.allergy_reaction_name_std             AS allergy_reaction_name,
    a.allergy_reaction_code_std             AS allergy_reaction_code,
    a.allergy_reaction_coding_system_std    AS allergy_reaction_coding_system,
    a.allergy_severity,
    a.allergen_name                         AS allergy_name_full,
    a.allergy_reaction_name                 AS allergy_reaction_name_full,
    a.allergy_status
FROM BRONZE.RGD_UDM_SILVER.ALLERGIES a
WHERE a.udm_active_flag = 'Y';
