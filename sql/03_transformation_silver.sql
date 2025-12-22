/* ============================================================
   PROJET : MutuelleProtect – Pipeline AssurSanté 360
   FICHIER : 03_transformation_silver.sql
   OBJECTIF :
   - Nettoyer les données BRONZE
   - Corriger les incohérences métier
   ============================================================ */

USE ROLE SYSADMIN;
USE DATABASE MUTUELLE_PROTECT;
USE SCHEMA SILVER;

---------------------------------------------------------------
-- 0. SÉQUENCE POUR CLÉ TECHNIQUE
---------------------------------------------------------------

CREATE SEQUENCE IF NOT EXISTS SEQ_SILVER_SOINS
START = 1
INCREMENT = 1;

---------------------------------------------------------------
-- 1. CRÉATION TABLE SILVER_SOINS
---------------------------------------------------------------

CREATE OR REPLACE TABLE SILVER_SOINS AS
WITH cleaned_data AS (

  SELECT
    SEQ_SILVER_SOINS.NEXTVAL AS prestation_NEW_id,
    id_prestation,
    nir_adherent_hash,

    TRY_TO_DATE(date_acte, 'DD/MM/YYYY') AS date_acte,
    UPPER(TRIM(code_acte)) AS code_acte,

    ABS(montant_depense) AS montant_depense,
    ABS(base_remb_securite_sociale) AS base_remb_securite_sociale,
    ABS(montant_vers_ro) AS montant_vers_ro,
    ABS(montant_vers_rc) AS montant_vers_rc,

    UPPER(TRIM(type_praticien)) AS type_praticien,

    -- Flags techniques
    CASE WHEN montant_depense < 0 THEN TRUE ELSE FALSE END AS was_regularisation,
    CASE WHEN COUNT(*) OVER (PARTITION BY id_prestation) > 1 THEN TRUE ELSE FALSE END AS was_duplicate_id,

    _loaded_at

  FROM BRONZE.RAW_SOINS
  WHERE
    -- Dates valides
    TRY_TO_DATE(date_acte, 'DD/MM/YYYY') IS NOT NULL
    AND TRY_TO_DATE(date_acte, 'DD/MM/YYYY') <= CURRENT_DATE()

    -- Champs métier obligatoires
    AND montant_depense IS NOT NULL
    AND montant_vers_ro IS NOT NULL
    AND montant_vers_rc IS NOT NULL
    AND code_acte IS NOT NULL AND TRIM(code_acte) != ''
    AND type_praticien IS NOT NULL AND TRIM(type_praticien) != ''

    -- HASH VALIDE UNIQUEMENT 
    AND LENGTH(nir_adherent_hash) = 64

  -- DÉDUPLICATION MÉTIER
  QUALIFY ROW_NUMBER() OVER (
    PARTITION BY
      id_prestation,
      date_acte,
      code_acte,
      montant_depense,
      type_praticien
    ORDER BY
      _loaded_at DESC
  ) = 1
)

SELECT
  prestation_NEW_id,
  id_prestation,
  nir_adherent_hash,
  date_acte,

  CASE
    WHEN type_praticien = 'GENERALISTE' THEN 'CS'
    WHEN type_praticien = 'OPHTALMO'     THEN 'OPT01'
    WHEN type_praticien = 'DENTISTE'     THEN 'DEN05'
    ELSE code_acte
  END AS code_acte,

  montant_depense,
  base_remb_securite_sociale,
  montant_vers_ro,
  montant_vers_rc,
  type_praticien,

  -- RAC
  GREATEST(
    montant_depense - (montant_vers_ro + montant_vers_rc),
    0
  ) AS reste_a_charge,

  -- Flags métier
  CASE
    WHEN (montant_depense - (montant_vers_ro + montant_vers_rc)) < 0
    THEN TRUE ELSE FALSE
  END AS is_rac_suspect,

  CASE
    WHEN code_acte !=
         CASE
           WHEN type_praticien = 'GENERALISTE' THEN 'CS'
           WHEN type_praticien = 'OPHTALMO'     THEN 'OPT01'
           WHEN type_praticien = 'DENTISTE'     THEN 'DEN05'
           ELSE code_acte
         END
    THEN TRUE ELSE FALSE
  END AS was_code_acte_corrected,

  was_duplicate_id AS is_duplicate_id,
  was_regularisation AS is_regularisation,

  CURRENT_TIMESTAMP() AS _processed_at

FROM cleaned_data;


---------------------------------------------------------------
-- 3. SILVER_SIMULATIONS : Nettoyage des logs JSON
---------------------------------------------------------------

CREATE OR REPLACE SEQUENCE SEQ_SILVER_SIMULATIONS
START = 1
INCREMENT = 1;

CREATE OR REPLACE TABLE SILVER_SIMULATIONS AS
WITH parsed_json AS (
  SELECT
    TRY_PARSE_JSON(raw_json_text) AS json_data,
    _loaded_at
  FROM BRONZE.RAW_LOGS
  WHERE TRY_PARSE_JSON(raw_json_text) IS NOT NULL
)
SELECT
  SEQ_SILVER_SIMULATIONS.NEXTVAL AS simulation_id,
  json_data:trace_id::STRING AS trace_id,
  json_data:contract_id::STRING AS contract_id,
  json_data:user_hash::STRING AS user_hash,
  json_data:action_type::STRING AS action_type,
  json_data:simulation_details:category::STRING AS category,
  json_data:simulation_details:equipment_price::FLOAT AS equipment_price,
  TRY_TO_TIMESTAMP(json_data:timestamp_utc::STRING) AS timestamp_utc,
  CURRENT_TIMESTAMP() AS _processed_at
  
FROM parsed_json

WHERE 1=1

  AND json_data:simulation_details:category::STRING = 'OPTICAL'  -- OPTICAL uniquement
  AND json_data:contract_id::STRING IS NOT NULL
  AND json_data:contract_id::STRING != ''
  AND json_data:trace_id::STRING IS NOT NULL
  AND json_data:simulation_details:equipment_price::FLOAT > 0;

---------------------------------------------------------------
-- 4. SILVER_CONTRATS : Nettoyage AVRO
---------------------------------------------------------------


CREATE OR REPLACE SEQUENCE SEQ_SILVER_CONTRATS
START = 1
INCREMENT = 1;

CREATE OR REPLACE TABLE SILVER_CONTRATS AS
SELECT
  SEQ_SILVER_CONTRATS.NEXTVAL AS NEW_id_contrat,

  raw_avro:contract_id::STRING AS contract_id,
  
  SHA2(raw_avro:nir_main_member::STRING, 256) AS nir_main_member_hash,

  UPPER(TRIM(raw_avro:offer_level::STRING)) AS offer_level,

  -- Conversion timestamp UNIX → DATE
  TO_DATE(
    TO_TIMESTAMP_NTZ(raw_avro:subscription_date::NUMBER)
  ) AS subscription_date,

  CURRENT_TIMESTAMP() AS _processed_at

FROM BRONZE.RAW_CONTRATS

WHERE 1=1
  
  AND raw_avro:contract_id IS NOT NULL
  AND raw_avro:nir_main_member IS NOT NULL
  AND raw_avro:offer_level IS NOT NULL
  AND subscription_date < CURRENT_DATE();
